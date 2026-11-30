using System;

namespace Sedulous.Engine.Project;

/// How the player's window presents its frames. Its cases are reflected: a settings editor offers
/// them by name.
[Reflect(.StaticFields)]
enum WindowPresentMode : uint8
{
	/// Waits for the display: a frame each refresh at most, no tearing.
	case Vsync;
	/// Does not wait: the newest frame shows at the next refresh, no tearing.
	case Mailbox;
	/// Does not wait: a frame shows at once, and may tear.
	case Immediate;
}
