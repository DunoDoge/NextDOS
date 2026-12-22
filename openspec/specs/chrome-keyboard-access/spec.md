# chrome-keyboard-access Specification

## Purpose
Keeping the app's own controls reachable with a hardware keyboard while the DOS guest
owns Tab, the direction keys and the Enter family.

## Requirements

### Requirement: A host chord opens the keyboard-reachable control panel

The system SHALL open a control panel when Ctrl+Alt+C is pressed, and SHALL consume
that chord so the guest receives neither its make nor its break. The chord SHALL be
ignored while another overlay owns the keyboard.

#### Scenario: Chord opens the panel on 2in1

- **WHEN** the guest is running, no overlay is open, and the user presses Ctrl+Alt+C
- **THEN** the control panel opens, the guest receives no key for that chord, and the
  first row is selected

#### Scenario: Chord is inert while a modal is open

- **WHEN** the settings sheet or the control panel is already open
- **THEN** Ctrl+Alt+C does not open another panel and does not reach the guest

### Requirement: The panel mirrors the chrome actions

The panel SHALL expose the actions a pointer user reaches through the title row and
the overlay: pause/resume, restart the emulator, mount the C: folder, mount a CD
image, release all held keys, and open settings, plus the in-app keyboard toggle on
touch form factors.

#### Scenario: Pausing from the panel

- **WHEN** the pause row is activated
- **THEN** the emulator pauses and the row reads 继续 immediately

#### Scenario: Opening settings from the panel

- **WHEN** the settings row is activated
- **THEN** the control panel closes and the settings sheet opens

### Requirement: The panel is fully operable from the keyboard

While the panel is open the guest SHALL receive no key injections, the direction keys
and Tab SHALL move an app-driven selection between rows (the rows never hold framework
focus on device), and Enter or Space SHALL activate the selected row. Esc and a tap
outside SHALL close the panel; a tap on the panel itself SHALL not.

#### Scenario: Navigating rows

- **WHEN** the panel is open and the user presses the down arrow twice
- **THEN** the selection moves two rows down and the guest's command line is unaffected

#### Scenario: Esc closes the panel

- **WHEN** the panel is open and the user presses Esc
- **THEN** the panel closes and subsequent Tab presses reach the guest again

### Requirement: Opening the panel releases held guest keys

Opening the control panel SHALL release every guest-held key, matching the other
modal surfaces.

#### Scenario: A key held behind the panel

- **WHEN** a key is held in the guest and the control panel opens
- **THEN** that key's release is injected and the guest stops auto-repeating it
