# Optional Photon typing signals

Flightdeck works without a typing publisher. The installed app reads the linked Finn session’s activity in read-only mode. The dots can differ from Messages while Finn uses tools or waits for approval.

`flightdeck-typing` is a Hermes plugin for the Finn profile. It observes the `gateway_platform_event` hook and handles only Photon’s `home_typing` event, which the adapter emits after its transport accepts a `start` or `stop` in the home conversation. The helper checks the private Flightdeck binding and the single active direct conversation. It never sends a typing event or changes a message.

Flightdeck does not install or enable it. To use it, copy `flightdeck-typing` into `~/.hermes/profiles/finn/plugins/`, add `flightdeck-typing` to `plugins.enabled` in that profile’s `config.yaml`, and restart the gateway. The plugin does nothing when loaded from any other location.

The helper writes `~/.hermes/profiles/finn/runtime/flightdeck-typing.json` atomically with owner-only permissions. It stores only the numeric session row, a Boolean and the event timestamp. Flightdeck accepts a matching signal in place of its work indicator. Refresh starts at least every eight seconds while typing. An unrefreshed start goes quiet after ten seconds. When removing the integration, remove the signal file to resume the default work indicator.

The Photon adapter must emit `home_typing`. Without that event, Flightdeck keeps its default work indicator.
