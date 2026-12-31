# Optional Photon typing signals

Flightdeck works without a typing publisher. The installed app reads the linked Finn session’s activity in read-only mode. The dots can differ from Messages while Finn uses tools or waits for approval.

For a transport with an outbound typing callback, `photon_typing.accepted_typing(chat, state)` publishes a local signal after the transport acknowledges a `start` or `stop`. Call it only for the Finn profile. The helper checks the configured home, the private Flightdeck binding and the single active direct conversation. It never sends a typing event or changes a message. It runs separately from Flightdeck and has no automatic registration or installation.

The helper writes `~/.hermes/profiles/finn/runtime/flightdeck-typing.json` atomically with owner-only permissions. It stores only the numeric session row, a Boolean and the event timestamp. Flightdeck accepts a matching signal in place of its work indicator. Refresh starts at least every eight seconds while typing. An unrefreshed start goes quiet after ten seconds. When removing the integration, remove the signal file to resume the default work indicator.

This is an adapter helper for transport developers. The Hermes installation used for development did not expose a compatible public typing callback. No gateway modifications are required to use Flightdeck.
