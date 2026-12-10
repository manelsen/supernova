//// The start hooks with the event types of the channels that record them.
//// `channel/channel_kit` declares the hooks without knowing any channel;
//// this is where the Discord and Telegram types are named.

import supernova/adapters/discord_gateway
import supernova/adapters/telegram
import supernova/channel/channel_kit

pub type StartHooks =
  channel_kit.StartHooks(discord_gateway.DiscordEvent, telegram.Update)
