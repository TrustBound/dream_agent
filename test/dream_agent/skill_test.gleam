//// Exercise both skill handlers through the public tool boundary.

import dream_agent/access.{create_tool_ref}
import dream_agent/error.{AgentError, agent_error_to_dream_error}
import dream_agent/failure.{
  DuplicateSkillField, InvalidSkillCompatibilityLength,
  InvalidSkillDescriptionLength, InvalidSkillHeader, InvalidSkillNameLength,
  InvalidSkillSpelling, MissingFrontmatter, MissingSkillDescription,
  MissingSkillDocument, MissingSkillName, NonTextSkillCompatibility,
  NonTextSkillDescription, NonTextSkillName, NonTextSkillTools,
  SkillFolderMismatch, UnclosedFrontmatter,
}
import dream_agent/outcome.{ConfigInvalid, DefinitionUnavailable, HistoryDenied}
import dream_agent/skill.{
  type Skill, type SkillEntry, type SkillMetadata, Skill, SkillDocument,
  SkillEntry, SkillFolder, SkillLoader, SkillMetadata, SkillSource,
}
import dream_agent/tool.{
  type ToolCall, type ToolFailure, Rejected, Returned, ToolFailure, get_contract,
  get_definition, text_output,
}
import dream_agent/tool_test.{original_call}
import dream_errors.{Invalid}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, nil}
import gleam/dict.{type Dict, from_list, insert, new}
import gleam/dynamic.{bool, int, list, properties, string}
import gleam/list.{map}
import gleam/option.{None, Some}
import gleam/string.{repeat}
import snippets/declared_tools.{declared_tools}
import snippets/echo_tool.{echo_tool}
import snippets/invocation.{invocation}
import snippets/registered_tool.{register_tool}
import snippets/skill_catalogue.{read_catalogue}
import snippets/skill_document.{skill_document}
import snippets/skill_fields.{skill_fields}
import snippets/skill_folders.{read_folders}
import snippets/skill_header.{read_header}
import snippets/skill_lengths.{portable_fields}
import snippets/skill_name.{check_folder}
import snippets/skill_resources.{skill_resources}

pub fn tests() -> TestSuite {
  describe("Skill resources", [
    it("clip literal blocks and retain extra indentation when folding", fn() {
      // Arrange
      let text =
        "name: |\n  alpha\n\ndescription: >\n  red\n    green\n  blue\nempty: |\nmetadata: {}\n"
      let expected =
        from_list([
          #("name", string("alpha\n")),
          #("description", string("red\n  green\nblue\n")),
          #("empty", string("")),
          #("metadata", properties([])),
        ])
      // Act
      let actual = read_header(text)
      // Assert
      actual
      |> should
      |> be_equal(Ok(expected))
      |> or_fail_with("Clip exactly the last break on nonempty blocks")
    }),
    it("recognize null fields and escaped backslashes", fn() {
      // Arrange
      let text = "disabled: false\nempty: # no value\npath: \"docs\\\\notes\"\n"
      let expected =
        from_list([
          #("disabled", bool(False)),
          #("empty", dynamic.nil()),
          #("path", string("docs\\notes")),
        ])
      // Act
      let actual = read_header(text)
      // Assert
      actual
      |> should
      |> be_equal(Ok(expected))
      |> or_fail_with("Preserve decoded scalar types")
    }),
    it("decode a folded header and select only currently offered tools", fn() {
      // Arrange
      let file =
        "---\r\nname: research # title\r\ndescription: >-\r\n  one\r\n  two\r\n\r\n  three\r\nallowed-tools: Inspect Shell(git:*)\r\n---\r\nbody"
      let snapshot = [SkillFolder("first", from_list([#("SKILL.md", file)]))]
      let offered = [register_tool(echo_tool(), nil)]
      // Act
      let assert Ok([entry]) =
        read_folders(
          "permitted",
          snapshot,
          read_folder,
          fn(_, text) { Ok(text) },
          read_header,
        )
      let actual = #(entry.metadata, declared_tools(entry, offered, resolve))
      // Assert
      actual
      |> should
      |> be_equal(#(
        SkillMetadata("research", "one two\nthree"),
        Ok(Some(offered)),
      ))
      |> or_fail_with("The header cannot add Shell to an offer")
    }),
    it("preserve quoted values and indented metadata", fn() {
      // Arrange
      let text =
        "# demo\nname: 'it''s #1' # note\ndescription: |+\n  start\n    detail\n\nmetadata:\n  'team': \"A: \\\"B\\\" # C\" # note\n  url: https://example.org/#fragment\nlicense: MIT\n"
      let expected =
        from_list([
          #("name", string("it's #1")),
          #("description", string("start\n  detail\n\n")),
          #(
            "metadata",
            properties([
              #(string("team"), string("A: \"B\" # C")),
              #(string("url"), string("https://example.org/#fragment")),
            ]),
          ),
          #("license", string("MIT")),
        ])
      // Act
      let actual = read_header(text)
      // Assert
      actual
      |> should
      |> be_equal(Ok(expected))
      |> or_fail_with("Preserve metadata and literal paragraphs")
    }),
    it("preserve types for required field checks", fn() {
      // Arrange
      let text = "name: 17\ndescription: true\nother: null\n"
      // Act
      let actual = read_header(text)
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(
          from_list([
            #("name", int(17)),
            #("description", bool(True)),
            #("other", dynamic.nil()),
          ]),
        ),
      )
      |> or_fail_with("Do not turn nontext into valid descriptions")
    }),
    it("reject duplicates even with a quoted spelling", fn() {
      // Arrange
      let texts = [
        "allowed-tools: Inspect\n'allowed-tools': Shell",
        "metadata:\n  a: secret\n  a: changed",
      ]
      let failure =
        Error(Invalid(
          "Duplicate skill field",
          AgentError(None, None, ConfigInvalid(DuplicateSkillField)),
        ))
      // Act
      let actual = map(texts, read_header)
      // Assert
      actual
      |> should
      |> be_equal([failure, failure])
      |> or_fail_with("Do not allow ambiguous declarations")
    }),
    it("refuse unsupported syntax without echoing data", fn() {
      // Arrange
      let texts = [
        "a: \"unfinished", "allowed-tools # ignored: Shell", "a: &private",
        "a: *private", "a: !tag private", "a: [1]", "a: {\"a\": 2}", "bad",
        "name:private", "  bad: indent", "a: 'private", "a: \"secret\"suffix",
        "metadata: private", "metadata:\n  a: hi\n b: no", "a: >2\n  secret",
        "a: bad: private", "<<: key",
      ]
      let failure =
        Error(Invalid(
          "Invalid or unsupported skill header",
          AgentError(None, None, ConfigInvalid(InvalidSkillHeader)),
        ))
      // Act
      let actual = map(texts, read_header)
      // Assert
      actual
      |> should
      |> be_equal(map(texts, fn(_) { failure }))
      |> or_fail_with("Return an explicit header fault")
    }),
    it(
      "match normalized folder basenames while retaining original metadata",
      fn() {
        // Arrange
        let metadata = SkillMetadata("  ｃafé-京2  ", "example")
        // Act
        let result = check_folder(metadata, "cafe\u{301}-京2")
        let mismatch = check_folder(metadata, "private-folder")
        // Assert
        #(result, mismatch, metadata.name)
        |> should
        |> be_equal(#(
          Ok(Nil),
          Error(Invalid(
            "Skill name and folder differ",
            AgentError(None, None, ConfigInvalid(SkillFolderMismatch)),
          )),
          "  ｃafé-京2  ",
        ))
        |> or_fail_with(
          "Use the folder basename without overwriting source text",
        )
      },
    ),
    it("report spelling errors without exposing the skill name", fn() {
      // Arrange
      let names = ["-a", "b-", "a--b", "a_b", "Écho", "a b", "a/b", "🙂"]
      let invalid =
        Error(Invalid(
          "Invalid skill name spelling",
          AgentError(None, None, ConfigInvalid(InvalidSkillSpelling)),
        ))
      // Act
      let results =
        map(names, fn(name) { check_folder(SkillMetadata(name, "ok"), name) })
      // Assert
      results
      |> should
      |> be_equal(map(names, fn(_) { invalid }))
      |> or_fail_with("Reject invalid portable names")
    }),
    it(
      "read root documents and relative resources from the same authorized snapshot",
      fn() {
        // Arrange
        let first =
          SkillFolder(
            "first",
            from_list([
              #("SKILL.md", 1),
              #("notes/SKILL.md", 2),
              #("scripts/example", 3),
            ]),
          )
        let second =
          SkillFolder(
            "second",
            from_list([#("SKILL.md", 4), #("notes/SKILL.md", 5)]),
          )
        let snapshot = [second, first]
        let metadata = SkillMetadata("research", "scope")
        // Act
        let actual =
          read_folders(
            "permitted",
            snapshot,
            read_folder,
            read_file,
            decode_header,
          )
        // Assert
        actual
        |> should
        |> be_equal(
          Ok([
            SkillEntry(
              "second",
              metadata,
              header_fields(),
              Skill("second", from_list([#("notes/SKILL.md", "reference")])),
            ),
            SkillEntry(
              "first",
              metadata,
              header_fields(),
              Skill(
                "first",
                from_list([
                  #("notes/SKILL.md", "notes"),
                  #("scripts/example", "plain text"),
                ]),
              ),
            ),
          ]),
        )
        |> or_fail_with(
          "Preserve order, repeated names and resource isolation without exposing the header",
        )
      },
    ),
    it("distinguish an empty folder listing from a refusal", fn() {
      // Arrange
      let snapshot = []
      // Act
      let actual =
        read_folders(
          "permitted",
          snapshot,
          read_folder,
          read_file,
          decode_header,
        )
      // Assert
      actual
      |> should
      |> be_equal(Ok([]))
      |> or_fail_with("Do not manufacture a skill")
    }),
    it("keep folder discovery failure and never open a file", fn() {
      // Arrange
      let snapshot = [SkillFolder("private", from_list([#("SKILL.md", 1)]))]
      // Act
      let actual =
        read_folders(
          "private",
          snapshot,
          read_folder,
          fn(_, _) { panic },
          decode_header,
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(folder_denied()))
      |> or_fail_with("Do not expose inaccessible folders")
    }),
    it(
      "reject a missing root document without reading a nested or differently cased file",
      fn() {
        // Arrange
        let snapshot = [
          SkillFolder(
            "private",
            from_list([#("skill.md", 1), #("other/SKILL.md", 2)]),
          ),
        ]
        // Act
        let actual =
          read_folders(
            "permitted",
            snapshot,
            read_folder,
            fn(_, _) { panic },
            decode_header,
          )
        // Assert
        actual
        |> should
        |> be_equal(
          Error(Invalid(
            "Missing SKILL.md",
            AgentError(None, None, ConfigInvalid(MissingSkillDocument)),
          )),
        )
        |> or_fail_with("Require the exact root file and omit private paths")
      },
    ),
    it("preserve a revoked document read before any resources", fn() {
      // Arrange
      let snapshot = [
        SkillFolder("private", from_list([#("SKILL.md", 0), #("asset", 99)])),
      ]
      // Act
      let actual =
        read_folders(
          "permitted",
          snapshot,
          read_folder,
          read_file,
          decode_header,
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(folder_denied()))
      |> or_fail_with("Do not read supporting files after a failed document")
    }),
    it(
      "keep a failed resource read from returning an incomplete collection",
      fn() {
        // Arrange
        let snapshot = [
          SkillFolder("first", from_list([#("SKILL.md", 1)])),
          SkillFolder("second", from_list([#("SKILL.md", 4), #("notes", 0)])),
        ]
        // Act
        let actual =
          read_folders(
            "permitted",
            snapshot,
            read_folder,
            read_file,
            decode_header,
          )
        // Assert
        actual
        |> should
        |> be_equal(Error(folder_denied()))
        |> or_fail_with("Do not publish a partial skill set")
      },
    ),
    it("distinguish a missing declaration from an empty allow list", fn() {
      // Arrange
      let skill = reviewed(header_fields())
      let offered = [register_tool(echo_tool(), nil)]
      // Act
      let actual = declared_tools(skill, offered, fn(_, _) { panic })
      // Assert
      actual
      |> should
      |> be_equal(Ok(None))
      |> or_fail_with("Only allowed-tools is a declaration")
    }),
    it(
      "return an explicit empty selection without consulting the registry",
      fn() {
        // Arrange
        let skill = with_declaration(string("   "))
        let offered = [register_tool(echo_tool(), nil)]
        // Act
        let actual = declared_tools(skill, offered, fn(_, _) { panic })
        // Assert
        actual
        |> should
        |> be_equal(Ok(Some([])))
        |> or_fail_with("An empty declaration selects nothing")
      },
    ),
    it("reject a non-text tool list without leaking field values", fn() {
      // Arrange
      let skill = with_declaration(list([string("private")]))
      // Act
      let actual = declared_tools(skill, [], fn(_, _) { panic })
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Skill allowed-tools must be text",
          AgentError(None, None, ConfigInvalid(NonTextSkillTools)),
        )),
      )
      |> or_fail_with("Do not interpret a malformed list as absent")
    }),
    it(
      "resolve complete declarations against the entry and preserve offered order",
      fn() {
        // Arrange
        let skill = with_declaration(string(" Shell(git:*)  Inspect Inspect "))
        let original = register_tool(echo_tool(), nil)
        let other = register_tool(echo_tool(), max)
        // Act
        let actual = declared_tools(skill, [original, other], resolve)
        // Assert
        actual
        |> should
        |> be_equal(Ok(Some([original, other])))
        |> or_fail_with(
          "Keep handlers in offered order and do not duplicate repeated references",
        )
      },
    ),
    it("never offer a replacement with the same display name", fn() {
      // Arrange
      let skill = with_declaration(string("Inspect"))
      let replacement = register_tool(echo_tool(), max)
      // Act
      let actual = declared_tools(skill, [replacement], resolve)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Some([])))
      |> or_fail_with("A name does not grant the replacement's identity")
    }),
    it("preserve a resolver refusal even after a successful selection", fn() {
      // Arrange
      let skill = with_declaration(string("Inspect Shell(*)"))
      let offered = [register_tool(echo_tool(), nil)]
      // Act
      let actual = declared_tools(skill, offered, resolve)
      // Assert
      actual
      |> should
      |> be_equal(Error(header_denied()))
      |> or_fail_with("Never silently drop an unrecognized declaration")
    }),

    it(
      "keep repeated names, origins, extra fields and separate resources",
      fn() {
        // Arrange
        let resources = from_list([#("a", "private")])
        let sources = [
          SkillSource("one", "---\nfields\n---\nfirst", resources),
          SkillSource("two", "---\nfields\n---\nsecond", new()),
        ]
        let loader = SkillLoader(sources, read_folder, decode_header)
        let metadata = SkillMetadata("research", "scope")
        let fields = header_fields()

        // Act
        let actual = read_catalogue("permitted", loader)

        // Assert
        actual
        |> should
        |> be_equal(
          Ok([
            SkillEntry("one", metadata, fields, Skill("first", resources)),
            SkillEntry("two", metadata, fields, Skill("second", new())),
          ]),
        )
        |> or_fail_with(
          "Keep each source independent even when the names match",
        )
      },
    ),
    it("return an empty authorized folder", fn() {
      // Arrange
      let loader = SkillLoader([], read_folder, decode_header)

      // Act
      let actual = read_catalogue("permitted", loader)

      // Assert
      actual
      |> should
      |> be_equal(Ok([]))
      |> or_fail_with("An authorized empty folder contains no skills")
    }),
    it("propagate denied folder access", fn() {
      // Arrange
      let loader = SkillLoader([], read_folder, decode_header)

      // Act
      let actual = read_catalogue("other", loader)

      // Assert
      actual
      |> should
      |> be_equal(Error(folder_denied()))
      |> or_fail_with("Refusal differs from an empty listing")
    }),
    it(
      "reject a malformed later entry without returning an incomplete list",
      fn() {
        // Arrange
        let loader =
          SkillLoader(
            [
              SkillSource("valid", "---\nfields\n---\nbody", new()),
              SkillSource("invalid", "private", new()),
            ],
            read_folder,
            decode_header,
          )

        // Act
        let actual = read_catalogue("permitted", loader)

        // Assert
        actual
        |> should
        |> be_equal(
          Error(Invalid(
            "Missing skill frontmatter",
            AgentError(None, None, ConfigInvalid(MissingFrontmatter)),
          )),
        )
        |> or_fail_with("Keep the underlying delimiter failure")
      },
    ),
    it("propagate a header decoder failure", fn() {
      // Arrange
      let loader =
        SkillLoader(
          [SkillSource("one", "---\nmalformed\n---\nprivate", new())],
          read_folder,
          decode_header,
        )

      // Act
      let actual = read_catalogue("permitted", loader)

      // Assert
      actual
      |> should
      |> be_equal(Error(header_denied()))
      |> or_fail_with("Never use an undecoded header")
    }),
    it("validate the decoded fields before returning a skill", fn() {
      // Arrange
      let loader =
        SkillLoader(
          [SkillSource("one", "---\nempty\n---\nprivate", new())],
          read_folder,
          decode_header,
        )

      // Act
      let actual = read_catalogue("permitted", loader)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Missing skill name",
          AgentError(None, None, ConfigInvalid(MissingSkillName)),
        )),
      )
      |> or_fail_with("Preserve required field failures")
    }),

    it(
      "retain decoded multiline skill descriptions and separate policy fields",
      fn() {
        // Arrange
        let fields =
          from_list([
            #("name", string("research")),
            #("description", string("Résumé\n  next\n")),
            #("allowed-tools", string("read")),
          ])
        // Act
        let actual = skill_fields(fields)
        // Assert
        actual
        |> should
        |> be_equal(Ok(SkillMetadata("research", "Résumé\n  next\n")))
        |> or_fail_with("Keep decoded text without folding in tool policy")
      },
    ),
    it("report missing skill name without source values", fn() {
      // Arrange
      let fields = from_list([#("description", string("private"))])
      // Act
      let actual = skill_fields(fields)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Missing skill name",
          AgentError(None, None, ConfigInvalid(MissingSkillName)),
        )),
      )
      |> or_fail_with(
        "Identify the precise header error without exposing private content",
      )
    }),
    it("count normalized name code points without rewriting metadata", fn() {
      // Arrange
      let short = SkillMetadata(" a ", "example")
      let full = SkillMetadata(repeat("e\u{301}", 64), "example")
      // Act
      let actual = #(check_lengths(short), check_lengths(full))
      // Assert
      actual
      |> should
      |> be_equal(#(Ok(short), Ok(full)))
      |> or_fail_with("Preserve the original at both valid name boundaries")
    }),
    it(
      "refuse empty and expanded skill names only on explicit validation",
      fn() {
        // Arrange
        let long = repeat("a", 63) <> "ﬁ"
        let fields =
          from_list([
            #("name", string(long)),
            #("description", string("example")),
          ])
        let assert Ok(loaded) = skill_fields(fields)
        let invalid =
          Error(Invalid(
            "Skill name must contain 1 to 64 characters",
            AgentError(None, None, ConfigInvalid(InvalidSkillNameLength)),
          ))
        // Act
        let actual = #(
          loaded.name,
          portable_fields(fields),
          check_lengths(SkillMetadata("  ", "example")),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(long, invalid, invalid))
        |> or_fail_with(
          "Leave custom loading unchanged and keep rejected names out of errors",
        )
      },
    ),
    it("count description code points including surrounding whitespace", fn() {
      // Arrange
      let short = SkillMetadata("x", "ú")
      let full = SkillMetadata("x", repeat("é", 1024))
      let long = SkillMetadata("x", full.description <> " ")
      let blank = SkillMetadata("x", "  ")
      let invalid =
        Error(Invalid(
          "Skill description must contain 1 to 1024 characters",
          AgentError(None, None, ConfigInvalid(InvalidSkillDescriptionLength)),
        ))
      // Act
      let actual = #(
        check_lengths(short),
        check_lengths(full),
        check_lengths(long),
        check_lengths(blank),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(Ok(short), Ok(full), invalid, invalid))
      |> or_fail_with(
        "Accept both boundaries and withhold rejected description text",
      )
    }),
    it("check optional compatibility text without disclosing its value", fn() {
      // Arrange
      let base =
        from_list([#("name", string("x")), #("description", string("y"))])
      let full = repeat("é", 500)
      let accepted = Ok(SkillMetadata("x", "y"))
      let oversized =
        Error(Invalid(
          "Skill compatibility exceeds 500 characters",
          AgentError(None, None, ConfigInvalid(InvalidSkillCompatibilityLength)),
        ))
      let wrong =
        Error(Invalid(
          "Skill compatibility must be text",
          AgentError(None, None, ConfigInvalid(NonTextSkillCompatibility)),
        ))
      // Act
      let actual = #(
        portable_fields(base),
        portable_fields(insert(base, "compatibility", string(full))),
        portable_fields(insert(base, "compatibility", string(full <> "x"))),
        portable_fields(insert(base, "compatibility", int(42))),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(accepted, accepted, oversized, wrong))
      |> or_fail_with(
        "Accept omission or valid text and report only the field fault",
      )
    }),
    it("report skill name must be text without source values", fn() {
      // Arrange
      let fields =
        from_list([#("description", string("private")), #("name", int(42))])
      // Act
      let actual = skill_fields(fields)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Skill name must be text",
          AgentError(None, None, ConfigInvalid(NonTextSkillName)),
        )),
      )
      |> or_fail_with(
        "Identify the precise header error without exposing private content",
      )
    }),
    it("report missing skill description without source values", fn() {
      // Arrange
      let fields = from_list([#("name", string("private"))])
      // Act
      let actual = skill_fields(fields)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Missing skill description",
          AgentError(None, None, ConfigInvalid(MissingSkillDescription)),
        )),
      )
      |> or_fail_with(
        "Identify the precise header error without exposing private content",
      )
    }),
    it("report skill description must be text without source values", fn() {
      // Arrange
      let fields =
        from_list([
          #("name", string("private")),
          #("description", list([string("private detail")])),
        ])
      // Act
      let actual = skill_fields(fields)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Skill description must be text",
          AgentError(None, None, ConfigInvalid(NonTextSkillDescription)),
        )),
      )
      |> or_fail_with(
        "Identify the precise header error without exposing private content",
      )
    }),
    it("preserve description blocks and later Markdown separators", fn() {
      // Arrange
      let source =
        "---\nname: example\ndescription: |\n  ---\n  more\n---\n# Title\n---\nbody\n"
      // Act
      let actual = skill_document(source)
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(SkillDocument(
          "name: example\ndescription: |\n  ---\n  more\n",
          "# Title\n---\nbody\n",
        )),
      )
      |> or_fail_with(
        "Expected the parser to preserve description blocks and later Markdown separators",
      )
    }),
    it("keep mixed line endings and Unicode text", fn() {
      // Arrange
      let source = "\u{feff}---\r\nname: café\r\n---\r\n\n中\r\n"
      // Act
      let actual = skill_document(source)
      // Assert
      actual
      |> should
      |> be_equal(Ok(SkillDocument("name: café\r\n", "\n中\r\n")))
      |> or_fail_with(
        "Expected the parser to keep mixed line endings and Unicode text",
      )
    }),
    it("keep the empty header available for field validation", fn() {
      // Arrange
      let source = "---\n---\nbody"
      // Act
      let actual = skill_document(source)
      // Assert
      actual
      |> should
      |> be_equal(Ok(SkillDocument("", "body")))
      |> or_fail_with(
        "Expected the parser to keep the empty header available for field validation",
      )
    }),
    it("accept a closing delimiter at end of input", fn() {
      // Arrange
      let source = "---\nname: x\n---"
      // Act
      let actual = skill_document(source)
      // Assert
      actual
      |> should
      |> be_equal(Ok(SkillDocument("name: x\n", "")))
      |> or_fail_with(
        "Expected the parser to accept a closing delimiter at end of input",
      )
    }),
    it("preserve a blank header line and delimiter whitespace", fn() {
      // Arrange
      let source = "--- \n\nname: val\n--- \t\ntext"
      // Act
      let actual = skill_document(source)
      // Assert
      actual
      |> should
      |> be_equal(Ok(SkillDocument("\nname: val\n", "text")))
      |> or_fail_with(
        "Expected the parser to preserve a blank header line and delimiter whitespace",
      )
    }),
    it("distinguish a missing header from an unclosed one", fn() {
      // Arrange
      let source = "# Title\n---\nbody"
      // Act
      let actual = skill_document(source)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Missing skill frontmatter",
          AgentError(None, None, ConfigInvalid(MissingFrontmatter)),
        )),
      )
      |> or_fail_with(
        "Expected the parser to distinguish a missing header from an unclosed one",
      )
    }),
    it("refuse an indented opening delimiter", fn() {
      // Arrange
      let source = "  ---\n---\n"
      // Act
      let actual = skill_document(source)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Missing skill frontmatter",
          AgentError(None, None, ConfigInvalid(MissingFrontmatter)),
        )),
      )
      |> or_fail_with(
        "Expected the parser to refuse an indented opening delimiter",
      )
    }),
    it("avoid exposing a private header in a missing delimiter error", fn() {
      // Arrange
      let source = "---\nname: private\n---suffix"
      // Act
      let actual = skill_document(source)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Unclosed skill frontmatter",
          AgentError(None, None, ConfigInvalid(UnclosedFrontmatter)),
        )),
      )
      |> or_fail_with(
        "Expected the parser to avoid exposing a private header in a missing delimiter error",
      )
    }),
    it("detect an opening delimiter without a following line", fn() {
      // Arrange
      let source = "---"
      // Act
      let actual = skill_document(source)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Unclosed skill frontmatter",
          AgentError(None, None, ConfigInvalid(UnclosedFrontmatter)),
        )),
      )
      |> or_fail_with(
        "Expected the parser to detect an opening delimiter without a following line",
      )
    }),
    it("advertise only the two read-only skill operations", fn() {
      // Arrange
      let assert [body, file] = skill_resources(load)
      // Act
      let assert Ok(first) = get_definition(body)
      let assert Ok(second) = get_definition(file)
      let actual = #(
        first.name,
        get_contract(body).read_only,
        second.name,
        get_contract(file).read_only,
      )
      // Assert
      actual
      |> should
      |> be_equal(#("load_skill", True, "read_skill_file", True))
      |> or_fail_with("Only read-only operations belong to this pair")
    }),
    it("return the requested body without any resource text", fn() {
      // Arrange
      let assert [body, _] = skill_resources(load)
      // Act
      let actual =
        invocation(
          body,
          original_call(),
          Ok(catalogue()),
          "{\"name\":\"build\"}",
        )
      // Assert
      actual
      |> should
      |> be_equal(Ok(Returned(text_output("Instructions"))))
      |> or_fail_with("The body must not include resource content")
    }),
    it("return a named resource only from the selected skill", fn() {
      // Arrange
      let assert [_, file] = skill_resources(load)
      // Act
      let actual =
        invocation(
          file,
          original_call(),
          Ok(catalogue()),
          "{\"name\":\"build\",\"path\":\"docs/start\"}",
        )
      // Assert
      actual
      |> should
      |> be_equal(Ok(Returned(text_output("Build guide"))))
      |> or_fail_with("A resource belongs to its own skill")
    }),
    it("reject a path outside the offered keys", fn() {
      // Arrange
      let assert [_, file] = skill_resources(load)
      // Act
      let actual =
        invocation(
          file,
          original_call(),
          Ok(catalogue()),
          "{\"name\":\"build\",\"path\":\"../private\"}",
        )
      // Assert
      actual
      |> should
      |> be_equal(Ok(Rejected(ToolFailure("Skill content unavailable"))))
      |> or_fail_with("No filesystem lookup is allowed")
    }),
    it("recheck the catalogue after a skill is withdrawn", fn() {
      // Arrange
      let assert [body, _] = skill_resources(load)
      let call = original_call()
      let input = "{\"name\":\"build\"}"
      let assert Ok(Returned(_)) =
        invocation(body, call, Ok(catalogue()), input)
      // Act
      let actual = invocation(body, call, Ok(new()), input)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Rejected(ToolFailure("Skill content unavailable"))))
      |> or_fail_with("A prior read must not grant another")
    }),
    it("retain the safe provider refusal before resource selection", fn() {
      // Arrange
      let assert [_, file] = skill_resources(load)
      let refusal = ToolFailure("Access revoked")
      // Act
      let actual =
        invocation(
          file,
          original_call(),
          Error(refusal),
          "{\"name\":\"build\",\"path\":\"docs/start\"}",
        )
      // Assert
      actual
      |> should
      |> be_equal(Ok(Rejected(refusal)))
      |> or_fail_with("Do not substitute a previous response")
    }),
  ])
}

fn read_file(snapshot, handle) {
  let assert [_, ..] = snapshot
  file_text(handle)
}

fn file_text(handle) {
  case handle {
    0 -> Error(folder_denied())
    1 -> Ok("---\nfields\n---\nfirst")
    2 -> Ok("notes")
    3 -> Ok("plain text")
    4 -> Ok("---\nfields\n---\nsecond")
    5 -> Ok("reference")
    _ -> panic
  }
}

fn reviewed(fields) {
  SkillEntry(
    "first",
    SkillMetadata("research", "scope"),
    fields,
    Skill("body", new()),
  )
}

fn with_declaration(value) {
  reviewed(insert(header_fields(), "allowed-tools", value))
}

fn resolve(entry: SkillEntry, declaration: String) {
  case entry.origin, declaration {
    "first", "Inspect" -> Ok(create_tool_ref(nil))
    "first", "Shell(git:*)" -> Ok(create_tool_ref(max))
    _, _ -> Error(header_denied())
  }
}

fn load(
  call: ToolCall,
  current: Result(Dict(String, Skill), ToolFailure),
) -> Result(Dict(String, Skill), ToolFailure) {
  let assert True = call == original_call()
  current
}

fn catalogue() -> Dict(String, Skill) {
  from_list([
    #(
      "build",
      Skill("Instructions", from_list([#("docs/start", "Build guide")])),
    ),
    #("review", Skill("Review", from_list([#("docs/start", "Review guide")]))),
  ])
}

fn read_folder(snapshot: List(item), folder: String) {
  case folder {
    "permitted" -> Ok(snapshot)
    _ -> Error(folder_denied())
  }
}

fn folder_denied() {
  agent_error_to_dream_error(AgentError(
    None,
    None,
    HistoryDenied("Skill folder unavailable"),
  ))
}

fn header_denied() {
  agent_error_to_dream_error(AgentError(None, None, DefinitionUnavailable))
}

fn decode_header(header: String) {
  case header {
    "fields\n" -> Ok(header_fields())
    "empty\n" -> Ok(new())
    _ -> Error(header_denied())
  }
}

fn header_fields() {
  from_list([
    #("name", string("research")),
    #("description", string("scope")),
    #("tools", list([string("inspect")])),
  ])
}

fn check_lengths(metadata: SkillMetadata) {
  portable_fields(
    from_list([
      #("name", string(metadata.name)),
      #("description", string(metadata.description)),
    ]),
  )
}
