//// Exercise both skill handlers through the public tool boundary.

import dream_agent/skill.{type Skill, Skill}
import dream_agent/tool.{
  type ToolCall, type ToolFailure, Rejected, Returned, ToolFailure, get_contract,
  get_definition, text_output,
}
import dream_agent/tool_test.{original_call}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/dict.{type Dict, from_list, new}
import snippets/invocation.{invocation}
import snippets/skill_resources.{skill_resources}

pub fn tests() -> TestSuite {
  describe("Skill resources", [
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
