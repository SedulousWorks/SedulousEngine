using System;

namespace Sedulous.Settings;

/// The user's own settings an application keeps (a player's <project>.user.settings.xml), which
/// it offers its subsystems on their manager (RegisterService): each reads and writes its own
/// section, and the application writes the file after they have shut down.
class ApplicationUserSettings
{
	/// BORROWED: the application's, outliving the service.
	public Settings Settings;

	public this(Settings settings)
	{
		Settings = settings;
	}
}
