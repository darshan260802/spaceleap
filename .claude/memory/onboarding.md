# Onboarding setup (asked, tested by the user and released in 1.11.0 on 2026-12-29)

## Asked for
- Step by step, one step per screen: AI model, voice, memory, then every other area with settings or permissions. Nothing missed.
- Each step says in short, plain words what the thing is and how it works, and changes the same stored settings as the settings window. Nothing is reset.
- Back, Next, Skip, progress, final screen.
- Shown once on a fresh install and once after updating from 1.10.0 or older. Never by itself again after finishing or skipping.
- A button in Settings > General starts it again with the same screens.

## Decided
- Skip leaves the whole setup, since Next already passes a step without changing it. The window's close button counts as Skip.
- Quitting doesn't count: macOS quits the app after Screen Recording is allowed, so the setup goes on at the same step.
- A task that starts closes the window, which doesn't count as Skip either.
- When started again from Settings it begins at the first step and never becomes due again.

## How it works
- AssistantCore/Setup.swift: `SetupStep` (order) and `SetupProgress` (when it is shown), tested in SetupTests. Stored as `setup` inside the "settings" default.
  Versions up to 1.10.0 never wrote `setup`, which is how an update is recognised. `hasFinishedWelcome` is still written, for going back to an older version.
- UI/SetupView.swift shows the sections of the settings pages themselves. A new setting added to one of those sections appears in both places. A new section or
  page has to be added to SetupView by hand.
- Poll permissions with `model.refreshPermissions()`, never `permissions.refresh()`: only the first starts the talk key and wake phrase once access is given.

- A closed NSWindow does NOT end its SwiftUI views: no onDisappear, tasks go on. `windowWillClose` therefore drops the content. Before that, an API key typed
  in Settings was lost when the window was closed without Return or Test Connection.
- Show the bar a moment after closing a window, or it loses the keyboard and hides itself.

## Not checked
The user tested fresh, update, Skip and Start Setup on 2026-12-29 and then asked to publish. Permission prompts, sign-in and voice recording inside the setup
were not tested by anyone. The website and README show docs/images/setup.png.

## Testing without the real settings
`sh scripts/try-setup.sh fresh` or `update`: "Spaceleap Setup Test" (app.spaceleap.SetupTest). `update` starts from a copy of the real settings.
