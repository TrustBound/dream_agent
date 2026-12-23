import dream_agent/provider.{type Capabilities, type Provider}
import dream_agent/recorder.{type Recorder, create_playback_provider}

pub fn playback_provider(
  active: Recorder,
  describe: fn(String) -> Capabilities,
) -> Provider {
  create_playback_provider(active, name: "example", describe:)
}
