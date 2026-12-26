//// Read authorized skill content from any harness without granting system access.

import dream_agent/access.{type ToolBinding, type ToolRef, get_skill_tools}
import dream_agent/error.{type AgentError}
import dream_agent/failure.{
  type ConfigFault, InvalidSkillCompatibilityLength,
  InvalidSkillDescriptionLength, InvalidSkillNameLength, InvalidSkillSpelling,
  MissingFrontmatter, MissingSkillDescription, MissingSkillDocument,
  MissingSkillName, NonTextSkillCompatibility, NonTextSkillDescription,
  NonTextSkillName, NonTextSkillTools, SkillFolderMismatch, UnclosedFrontmatter,
}
import dream_agent/internal/provider/problem.{create_error}
import dream_agent/internal/skill/frontmatter.{parse_fields}
import dream_agent/outcome.{ConfigInvalid}
import dream_agent/schema.{type Schema, build_schema, field, string_schema}
import dream_agent/tool.{
  type Tool, type ToolCall, type ToolFailure, type ToolOutput, ToolFailure,
  set_read_only, text_output, tool,
}
import dream_errors.{type Error}
import gleam/dict.{type Dict, delete, from_list, get, to_list}
import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode.{run, string}
import gleam/list.{filter, length, reverse, try_map}
import gleam/option.{type Option, None, Some}
import gleam/result.{replace_error, try}
import gleam/set
import gleam/string.{
  concat, is_empty, lowercase, split, split_once, to_utf_codepoints, trim,
  trim_end,
}

/// Untrusted parts of a skill source before YAML validation or publication.
pub type SkillDocument {
  /// Preserve the header and Markdown verbatim, excluding the delimiter lines.
  SkillDocument(frontmatter: String, body: String)
}

/// Untrusted display fields from the decoded skill header. These fields
/// cannot authorize publication, instruction loading or tool execution.
pub type SkillMetadata {
  /// Preserve both strings exactly as decoded by the source adapter.
  SkillMetadata(name: String, description: String)
}

/// Reviewed text available to this caller. Use a consistent snapshot for
/// the body and the permitted resources of each skill.
pub type Skill {
  /// Resource keys are local to this skill and do not resolve host paths.
  Skill(body: String, files: Dict(String, String))
}

/// A single authorized folder snapshot. Keep identities separate from paths.
pub type SkillSource {
  /// Include only resources this caller can read from this exact version.
  SkillSource(origin: String, document: String, resources: Dict(String, String))
}

/// One authorized directory in a stable snapshot. Map each relative name
/// to a file handle. The handles need not be filesystem paths.
pub type SkillFolder(file) {
  /// Include the root SKILL.md and only resources approved for text access.
  SkillFolder(origin: String, files: Dict(String, file))
}

/// Bind folder enumeration and YAML decoding to a trusted adapter.
pub type SkillLoader(snapshot) {
  /// Authorize and resolve the entire source snapshot before returning it.
  /// The decoder rejects malformed or ambiguous mappings.
  SkillLoader(
    snapshot: snapshot,
    read: fn(snapshot, String) -> Result(List(SkillSource), Error(AgentError)),
    decode: fn(String) -> Result(Dict(String, Dynamic), Error(AgentError)),
  )
}

/// Untrusted data awaiting application review. No tool grant is implied.
pub type SkillEntry {
  /// Retain every field so callers can validate extensions before publication.
  SkillEntry(
    origin: String,
    metadata: SkillMetadata,
    fields: Dict(String, Dynamic),
    content: Skill,
  )
}

type Resource {
  Resource(name: String, path: String)
}

/// Assemble skill sources from approved folders in the order supplied.
/// Resolve the exact root SKILL.md and each resource through the same
/// snapshot. The adapter checks access and version on every read.
///
/// ### Read approved folders with snapshot handles <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/skill_folders.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/skill.{
///   type SkillEntry, type SkillFolder, create_skill_loader, load_skills,
/// }
/// import dream_errors.{type Error}
/// import gleam/dict.{type Dict}
/// import gleam/dynamic.{type Dynamic}
///
/// pub fn read_folders(
///   root: String,
///   snapshot: snapshot,
///   folders: fn(snapshot, String) ->
///     Result(List(SkillFolder(file)), Error(AgentError)),
///   read: fn(snapshot, file) -> Result(String, Error(AgentError)),
///   decode: fn(String) -> Result(Dict(String, Dynamic), Error(AgentError)),
/// ) -> Result(List(SkillEntry), Error(AgentError)) {
///   let loader = create_skill_loader(snapshot, folders:, read:, decode:)
///   load_skills(folder: root, using: loader)
/// }
/// ```
pub fn create_skill_loader(
  snapshot: snapshot,
  folders folders: fn(snapshot, String) ->
    Result(List(SkillFolder(file)), Error(AgentError)),
  read read: fn(snapshot, file) -> Result(String, Error(AgentError)),
  decode decode: fn(String) -> Result(Dict(String, Dynamic), Error(AgentError)),
) -> SkillLoader(snapshot) {
  // The stored reader keeps the folder and file adapters together.
  SkillLoader(
    snapshot,
    fn(view, root) { load_sources(view, root, folders, read) },
    decode,
  )
}

/// Resolve the experimental, space-separated allowed-tools field against
/// the trusted registry for the reviewed entry. A missing declaration
/// returns None. An empty declaration selects no tools. Preserve the
/// current handlers and recheck permissions and arguments on dispatch.
/// Reject any declaration whose full meaning the resolver cannot enforce.
///
/// ### Narrow tools with a trusted resolver <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/declared_tools.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/access.{type ToolBinding, type ToolRef}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/skill.{type SkillEntry, find_skill_tools}
/// import dream_errors.{type Error}
/// import gleam/option.{type Option}
///
/// pub fn declared_tools(
///   entry: SkillEntry,
///   offered: List(ToolBinding(services)),
///   resolve: fn(SkillEntry, String) -> Result(ToolRef, Error(AgentError)),
/// ) -> Result(Option(List(ToolBinding(services))), Error(AgentError)) {
///   find_skill_tools(entry, offered, resolve:)
/// }
/// ```
pub fn find_skill_tools(
  entry: SkillEntry,
  offered: List(ToolBinding(services)),
  resolve resolve: fn(SkillEntry, String) -> Result(ToolRef, Error(AgentError)),
) -> Result(Option(List(ToolBinding(services))), Error(AgentError)) {
  case get(entry.fields, "allowed-tools") {
    Error(Nil) -> Ok(None)
    Ok(value) -> parse_declarations(value, entry, offered, resolve)
  }
}

/// Read the authorized folder once and validate every returned document.
/// Keep entries in source order, including repeated names. Only publish
/// after resolving conflicts and checking current access and metadata.
///
/// ### Load an authorized skill catalogue <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/skill_catalogue.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/skill.{type SkillEntry, type SkillLoader, load_skills}
/// import dream_errors.{type Error}
///
/// pub fn read_catalogue(
///   folder: String,
///   loader: SkillLoader(snapshot),
/// ) -> Result(List(SkillEntry), Error(AgentError)) {
///   load_skills(folder:, using: loader)
/// }
/// ```
pub fn load_skills(
  folder folder: String,
  using loader: SkillLoader(snapshot),
) -> Result(List(SkillEntry), Error(AgentError)) {
  use sources <- try(loader.read(loader.snapshot, folder))
  try_map(sources, parse_entry(_, loader))
}

/// Separate the YAML source from the Markdown at unindented delimiter
/// lines. Preserve line endings and all later Markdown separators. This
/// step neither decodes the YAML nor authorizes the document.
///
/// ### Separate skill metadata from Markdown <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/skill_document.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/skill.{type SkillDocument, parse_skill_document}
/// import dream_errors.{type Error}
///
/// pub fn skill_document(
///   source: String,
/// ) -> Result(SkillDocument, Error(AgentError)) {
///   parse_skill_document(source)
/// }
/// ```
pub fn parse_skill_document(
  source: String,
) -> Result(SkillDocument, Error(AgentError)) {
  let text = case source {
    "\u{FEFF}" <> rest -> rest
    _ -> source
  }
  parse_opening(text)
}

/// Check the presence and text types of the two required fields in a
/// decoded mapping. Do not coerce numbers or include private values in
/// errors. The source adapter still validates field contents and retains
/// the original metadata for policy and tool selection.
///
/// ### Check required skill fields after decoding YAML <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/skill_fields.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/skill.{type SkillMetadata, validate_skill_fields}
/// import dream_errors.{type Error}
/// import gleam/dict.{type Dict}
/// import gleam/dynamic.{type Dynamic}
///
/// pub fn skill_fields(
///   fields: Dict(String, Dynamic),
/// ) -> Result(SkillMetadata, Error(AgentError)) {
///   validate_skill_fields(fields)
/// }
/// ```
pub fn validate_skill_fields(
  fields: Dict(String, Dynamic),
) -> Result(SkillMetadata, Error(AgentError)) {
  use name <- try(require_text(
    fields,
    "name",
    MissingSkillName,
    NonTextSkillName,
  ))
  use description <- try(require_text(
    fields,
    "description",
    MissingSkillDescription,
    NonTextSkillDescription,
  ))
  Ok(SkillMetadata(name, description))
}

/// Check field lengths separately from loading and tool authorization.
/// Follow the Agent Skills reference validator for name length. Count
/// Unicode code points after trimming and compatibility normalization.
/// Require 1 to 64 normalized name characters. Descriptions must contain
/// non-whitespace text and at most 1024 original Unicode code points.
/// Optional compatibility text may contain at most 500 code points.
/// The original metadata remains unchanged, including its whitespace.
/// The harness still checks directory identity, spelling and extensions.
///
/// ### Check skill lengths before export <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/skill_lengths.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/skill.{type SkillMetadata, validate_skill_lengths}
/// import dream_errors.{type Error}
/// import gleam/dict.{type Dict}
/// import gleam/dynamic.{type Dynamic}
///
/// pub fn portable_fields(
///   fields: Dict(String, Dynamic),
/// ) -> Result(SkillMetadata, Error(AgentError)) {
///   validate_skill_lengths(fields)
/// }
/// ```
pub fn validate_skill_lengths(
  fields: Dict(String, Dynamic),
) -> Result(SkillMetadata, Error(AgentError)) {
  use metadata <- try(validate_skill_fields(fields))
  use Nil <- try(check_name(metadata))
  use Nil <- try(check_description(metadata))
  use Nil <- try(check_compatibility(fields))
  Ok(metadata)
}

/// Decode a skill mapping without its delimiters. Supply this callback to
/// the loader for simple YAML or provide your own for other syntax.
/// Required field checks and tool authorization remain separate.
///
/// ### Decode a skill header <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/skill_header.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/skill.{parse_frontmatter}
/// import dream_errors.{type Error}
/// import gleam/dict.{type Dict}
/// import gleam/dynamic.{type Dynamic}
///
/// pub fn read_header(
///   text: String,
/// ) -> Result(Dict(String, Dynamic), Error(AgentError)) {
///   parse_frontmatter(text)
/// }
/// ```
pub fn parse_frontmatter(
  text: String,
) -> Result(Dict(String, Dynamic), Error(AgentError)) {
  case parse_fields(text) {
    Ok(fields) -> Ok(fields)
    Error(fault) -> Error(create_error(ConfigInvalid(fault)))
  }
}

/// Check the normalized name against an authorized folder basename.
/// Preserve the source strings. Supply the folder name without a parent path.
///
/// ### Check a skill folder <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/skill_name.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/skill.{type SkillMetadata, validate_skill_name}
/// import dream_errors.{type Error}
///
/// pub fn check_folder(
///   metadata: SkillMetadata,
///   folder: String,
/// ) -> Result(Nil, Error(AgentError)) {
///   validate_skill_name(metadata, folder: folder)
/// }
/// ```
pub fn validate_skill_name(
  metadata: SkillMetadata,
  folder folder: String,
) -> Result(Nil, Error(AgentError)) {
  use Nil <- try(check_name(metadata))
  let name = get_normalized_name(trim(metadata.name))
  use Nil <- try(validate_spelling(name))
  case get_normalized_name(folder) == name {
    True -> Ok(Nil)
    False -> Error(create_error(ConfigInvalid(SkillFolderMismatch)))
  }
}

/// Use a trusted reader to supply the current caller’s permitted skills
/// on each invocation. Load only reviewed content and return safe failures.
/// Both tools use exact catalogue keys. They never open paths or run scripts.
/// Check permission on each bound tool before invoking it.
///
/// ### Read authorized skill content <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/skill_resources.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/skill.{type Skill, create_skill_tools}
/// import dream_agent/tool.{type Tool, type ToolCall, type ToolFailure}
/// import gleam/dict.{type Dict}
///
/// pub fn skill_resources(
///   load: fn(ToolCall, services) -> Result(Dict(String, Skill), ToolFailure),
/// ) -> List(Tool(services)) {
///   create_skill_tools(load)
/// }
/// ```
pub fn create_skill_tools(
  load: fn(ToolCall, services) -> Result(Dict(String, Skill), ToolFailure),
) -> List(Tool(services)) {
  // Each stored handler consults the current authorized catalogue.
  let body =
    tool(
      name: "load_skill",
      description: "Read the instructions for an offered skill.",
      input: build_body(),
      run: fn(name, call, services) { get_body(load, call, services, name) },
    )
  let resource =
    tool(
      name: "read_skill_file",
      description: "Read an offered text resource of a skill.",
      input: build_resource(),
      run: fn(request, call, services) {
        get_resource(load, call, services, request)
      },
    )
  [set_read_only(body), set_read_only(resource)]
}

fn check_compatibility(fields) {
  case get(fields, "compatibility") {
    Error(Nil) -> Ok(Nil)
    Ok(value) -> check_environment(value)
  }
}

fn check_environment(value) {
  use text <- try(replace_error(
    run(value, string),
    create_error(ConfigInvalid(NonTextSkillCompatibility)),
  ))
  check_length(
    length(to_utf_codepoints(text)) <= 500,
    InvalidSkillCompatibilityLength,
  )
}

@external(erlang, "dream_agent_skill_ffi", "valid_name")
fn is_alphanumeric_name(name: String) -> Bool

fn validate_spelling(name) {
  case is_valid_spelling(name) {
    True -> Ok(Nil)
    False -> Error(create_error(ConfigInvalid(InvalidSkillSpelling)))
  }
}

fn is_valid_spelling(name) -> Bool {
  lowercase(name) == name && is_alphanumeric_name(name)
}

fn check_name(metadata: SkillMetadata) {
  let size =
    metadata.name |> trim |> get_normalized_name |> to_utf_codepoints |> length
  check_length(size >= 1 && size <= 64, InvalidSkillNameLength)
}

fn check_description(metadata: SkillMetadata) {
  let size = metadata.description |> to_utf_codepoints |> length
  check_length(
    has_text(trim(metadata.description)) && size <= 1024,
    InvalidSkillDescriptionLength,
  )
}

fn check_length(valid, fault) {
  case valid {
    True -> Ok(Nil)
    False -> Error(create_error(ConfigInvalid(fault)))
  }
}

@external(erlang, "unicode", "characters_to_nfkc_binary")
fn get_normalized_name(value: String) -> String

fn load_sources(
  snapshot: snapshot,
  root: String,
  folders: fn(snapshot, String) ->
    Result(List(SkillFolder(file)), Error(AgentError)),
  read: fn(snapshot, file) -> Result(String, Error(AgentError)),
) -> Result(List(SkillSource), Error(AgentError)) {
  use candidates <- try(folders(snapshot, root))
  try_map(candidates, load_source(_, snapshot, read))
}

fn load_source(
  folder: SkillFolder(file),
  snapshot: snapshot,
  read: fn(snapshot, file) -> Result(String, Error(AgentError)),
) -> Result(SkillSource, Error(AgentError)) {
  use handle <- try(replace_error(
    get(folder.files, "SKILL.md"),
    create_error(ConfigInvalid(MissingSkillDocument)),
  ))
  use document <- try(read(snapshot, handle))
  let resources = delete(folder.files, "SKILL.md") |> to_list
  use files <- try(try_map(resources, load_resource(_, snapshot, read)))
  Ok(SkillSource(folder.origin, document, from_list(files)))
}

fn load_resource(
  resource: #(String, file),
  snapshot: snapshot,
  read: fn(snapshot, file) -> Result(String, Error(AgentError)),
) -> Result(#(String, String), Error(AgentError)) {
  use text <- try(read(snapshot, resource.1))
  Ok(#(resource.0, text))
}

fn parse_declarations(
  value: Dynamic,
  entry: SkillEntry,
  offered: List(ToolBinding(services)),
  resolve: fn(SkillEntry, String) -> Result(ToolRef, Error(AgentError)),
) -> Result(Option(List(ToolBinding(services))), Error(AgentError)) {
  use text <- try(replace_error(
    run(value, string),
    create_error(ConfigInvalid(NonTextSkillTools)),
  ))
  let declarations = split(text, " ") |> filter(has_text)
  use references <- try(try_map(declarations, resolve(entry, _)))
  Ok(Some(get_skill_tools(offered, allowed: set.from_list(references))))
}

fn has_text(text: String) -> Bool {
  !is_empty(text)
}

fn parse_entry(
  source: SkillSource,
  loader: SkillLoader(snapshot),
) -> Result(SkillEntry, Error(AgentError)) {
  use document <- try(parse_skill_document(source.document))
  use fields <- try(loader.decode(document.frontmatter))
  use metadata <- try(validate_skill_fields(fields))
  Ok(SkillEntry(
    source.origin,
    metadata,
    fields,
    Skill(document.body, source.resources),
  ))
}

fn build_body() -> Schema(String) {
  use name <- field("name", string_schema(), "Offered skill name")
  build_schema(name)
}

fn build_resource() -> Schema(Resource) {
  use name <- field("name", string_schema(), "Offered skill name")
  use path <- field("path", string_schema(), "Resource key within that skill")
  build_schema(Resource(name, path))
}

fn get_body(
  load: fn(ToolCall, services) -> Result(Dict(String, Skill), ToolFailure),
  call: ToolCall,
  services: services,
  name: String,
) -> Result(ToolOutput, ToolFailure) {
  use skills <- try(load(call, services))
  use skill <- try(find_entry(skills, name))
  Ok(text_output(skill.body))
}

fn get_resource(
  load: fn(ToolCall, services) -> Result(Dict(String, Skill), ToolFailure),
  call: ToolCall,
  services: services,
  request: Resource,
) -> Result(ToolOutput, ToolFailure) {
  use skills <- try(load(call, services))
  use skill <- try(find_entry(skills, request.name))
  use text <- try(find_entry(skill.files, request.path))
  Ok(text_output(text))
}

fn find_entry(
  entries: Dict(String, value),
  key: String,
) -> Result(value, ToolFailure) {
  case get(entries, key) {
    Ok(value) -> Ok(value)
    Error(Nil) -> Error(ToolFailure("Skill content unavailable"))
  }
}

fn parse_opening(text: String) -> Result(SkillDocument, Error(AgentError)) {
  let #(line, rest) = get_line(text)
  case trim_end(line) == "---" {
    True -> parse_header(rest, [])
    False -> Error(create_error(ConfigInvalid(MissingFrontmatter)))
  }
}

fn get_line(text: String) -> #(String, String) {
  case split_once(text, "\n") {
    Ok(#(line, rest)) -> #(line <> "\n", rest)
    Error(Nil) -> #(text, "")
  }
}

fn parse_header(
  remaining: String,
  lines: List(String),
) -> Result(SkillDocument, Error(AgentError)) {
  let #(line, rest) = get_line(remaining)
  case trim_end(line) == "---" {
    True -> Ok(SkillDocument(concat(reverse(lines)), rest))
    False -> parse_next_line(line, rest, lines)
  }
}

fn parse_next_line(
  line: String,
  rest: String,
  lines: List(String),
) -> Result(SkillDocument, Error(AgentError)) {
  case rest {
    "" -> Error(create_error(ConfigInvalid(UnclosedFrontmatter)))
    _ -> parse_header(rest, [line, ..lines])
  }
}

fn require_text(
  fields: Dict(String, Dynamic),
  key: String,
  missing: ConfigFault,
  invalid: ConfigFault,
) -> Result(String, Error(AgentError)) {
  case get(fields, key) {
    Error(Nil) -> Error(create_error(ConfigInvalid(missing)))
    // Decoder diagnostics can include private source data. Expose only the field fault.
    Ok(value) ->
      replace_error(run(value, string), create_error(ConfigInvalid(invalid)))
  }
}
