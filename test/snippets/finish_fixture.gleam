import dream_agent/mock_model.{type Script, stop_script}

pub fn finish_fixture(script: Script) -> Nil {
  stop_script(script)
}
