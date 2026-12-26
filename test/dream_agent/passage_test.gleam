import dream_access.{Actor, AllRows, ForPerson, Principal, SharedAccess}
import dream_agent/history.{Derived, Original, Source, Sourced}
import dream_agent/identity.{RunId, SessionId}
import dream_agent/memory.{type Search, Owner, Search}
import dream_agent/passage.{type Passage, Markdown, Passage, split_markdown}
import dream_agent/store/in_memory.{
  create_in_memory_store, start_collection, stop_collection,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_oid, nil}
import gleam/string.{contains}
import snippets/outline.{by_title}

pub fn tests() -> TestSuite {
  describe("Markdown ingestion", [
    it("preserve original Unicode offsets and newlines across strategies", fn() {
      // Arrange
      let source = Original(position(1))
      let text = "é\r\n# A\n\n# B"
      let document = Markdown(source, text)
      // Act
      let headings = by_title(document)
      let intact = split_markdown(document, before: keep)
      let lines = split_markdown(document, before: separate)
      // Assert
      #(headings, intact, lines)
      |> should
      |> be_equal(
        #(
          [
            Passage(source, 0, "é\r\n"),
            Passage(source, 4, "# A\n\n"),
            Passage(source, 9, "# B"),
          ],
          [Passage(source, 0, text)],
          [
            Passage(source, 0, "é\r\n"),
            Passage(source, 4, "# A\n"),
            Passage(source, 8, "\n"),
            Passage(source, 9, "# B"),
          ],
        ),
      )
      |> or_fail_with("Expected the original UTF-8 positions for each strategy")
    }),
    it("return no synthetic empty passage at either boundary", fn() {
      // Arrange
      let source = Original(position(1))
      // Act
      let empty = by_title(Markdown(source, ""))
      let final = by_title(Markdown(source, "# A\n"))
      // Assert
      #(empty, final)
      |> should
      |> be_equal(#([], [Passage(source, 0, "# A\n")]))
      |> or_fail_with("Expected just the original bytes")
    }),
    it("retrieve a section with both its stored and original identities", fn() {
      // Arrange
      let first = position(1)
      let original = Original(first)
      let document = Markdown(original, "# A\n# B\n")
      let assert [left, right] = by_title(document)
      let audience =
        SharedAccess(
          AllRows(Actor(ForPerson(Principal("lee", "red", [])), [])),
          [],
        )
      let data = start_collection(matches: matches, visible: visible)
      let store = create_in_memory_store(data, writer: audience, tools: tools)
      let derived = Derived(position(3), [first])
      let assert Ok(Nil) =
        store.save(left, Owner, Derived(position(2), [first]))
      let assert Ok(Nil) = store.save(right, Owner, derived)
      // Act
      let actual = store.find(Search("B"), audience)
      stop_collection(data)
      // Assert
      actual
      |> should
      |> be_equal(Ok([Sourced(derived, Passage(original, 4, "# B\n"))]))
      |> or_fail_with(
        "Expected original position on the matching typed passage",
      )
    }),
  ])
}

fn tools() {
  []
}

fn visible(_, _) {
  True
}

fn matches(query: Search, passage: Passage) {
  contains(passage.text, query.text)
}

fn keep(_) {
  False
}

fn separate(_) {
  True
}

fn position(index) {
  Source("red", SessionId(nil), RunId(max), index, namespace_oid)
}
