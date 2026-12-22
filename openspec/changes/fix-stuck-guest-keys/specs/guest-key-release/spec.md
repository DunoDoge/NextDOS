# Spec Delta

## Purpose

Recovering the DOS guest from keys stuck held down: a release-all escape hatch,
injection deduplication so host auto-repeat cannot flood the guest, and release
guarantees for every on-screen key surface when it unmounts or hands off input.

## ADDED Requirements

### Requirement: All guest-held keys can be released on demand

The system SHALL provide a user-reachable release-all action that injects a release
for every key currently held down in the guest, including keys whose press the guest
is auto-repeating. After the action, no injected key remains held and the in-guest
auto-repeat of every such key stops.

#### Scenario: Endless completion cycling stops

- **WHEN** a key press's release was lost and the guest auto-repeats that key so the
  DOS shell endlessly cycles command-line completion candidates
- **THEN** invoking the release-all action stops the cycling without restarting the
  emulator, and normal typing works afterwards

#### Scenario: Release-all is reachable from the quick menu

- **WHEN** the quick menu is open
- **THEN** it offers a 释放所有按键 action that performs the release-all

### Requirement: Opening an overlay releases guest-held keys

The system SHALL release all guest-held keys when the quick menu or the settings
sheet opens. Input injection is declined while such an overlay is open, so a key may
not remain held in the guest behind the overlay.

#### Scenario: Quick menu opens while a key is held

- **WHEN** a key is held in the guest and the quick menu opens
- **THEN** every guest-held key is released

#### Scenario: Settings sheet opens while a key is held

- **WHEN** a key is held in the guest and the settings sheet opens
- **THEN** every guest-held key is released

### Requirement: Repeated key-down injections are deduplicated

The system SHALL inject at most one consecutive key-down per key into the guest while
no release for that key was injected in between; additional key-down events for an
already-down key SHALL be dropped, so the guest's own typematic emulation remains the
only repeat source. A key-up SHALL always be injected and re-enable the key. The
down state SHALL clear when the emulator is reset or stopped (a stop is followed by a
fresh keyboard on the next start).

#### Scenario: Host auto-repeat flood collapses to one make

- **WHEN** the OS delivers repeated key-down events for a key whose key-down was
  already injected
- **THEN** the guest receives a single make for that key until its key-up is injected

#### Scenario: Key-up always passes

- **WHEN** a key-up arrives for a key whose key-down was injected (or was never
  latched)
- **THEN** the key-up is injected and a following key-down is injected again

#### Scenario: Emulator reset or stop clears the down state

- **WHEN** the emulator is reset or stopped while a key is latched down
- **THEN** the latch clears so the first key-down of the fresh run is injected

### Requirement: Key surfaces release held keys on unmount

Every on-screen key surface SHALL inject releases for the keys it holds in the guest
when it unmounts: a non-sticky key whose touch is still down, and every latched
modifier.

#### Scenario: Keyboard panel unmounts mid-press

- **WHEN** the in-app keyboard panel unmounts while a non-sticky key's touch is down
- **THEN** that key's release is injected into the guest

#### Scenario: Control key bar unmounts with latched modifiers

- **WHEN** the control key bar unmounts with Ctrl or Alt latched on
- **THEN** each latched modifier's release is injected into the guest

### Requirement: Key injection is diagnosable from the log

The system SHALL log every key injection attempt with its key code and pressed/released
state at debug level, before any deduplication or forwarding and including attempts
made while the emulator is not running, so an on-device repro of a key-delivery issue
shows the exact down/up sequence the platform delivered.

#### Scenario: Stuck-key repro is discriminated by the log

- **WHEN** a stuck-key repro runs with debug logging enabled
- **THEN** the log shows whether the sequence was a lone key-down with no key-up or a
  flood of repeated key-downs, distinguishing the platform-side loss variant

### Requirement: A guest-owned key whose platform key-up is lost releases itself

For a guest-owned key whose platform key-up never reaches the app (measured on device:
Tab at the `onKeyPreIme` stage, while the direction keys and Enter deliver both
halves), the system SHALL inject the key once per platform key-down as a make/break
pair, so no press can leave the guest's typematic armed and the DOS shell cannot keep
re-running command-line completion after the key was released. A key-up the platform
does deliver SHALL still be injected.

#### Scenario: Tab press leaves nothing held

- **WHEN** a Tab key-down reaches the `onKeyPreIme` stage and no key-up ever follows
- **THEN** the guest receives exactly one make and one break, the command line
  completes once, and no further completion cycling happens afterwards

#### Scenario: A delivered key-up still passes

- **WHEN** the platform does deliver the key-up for such a key
- **THEN** that key-up is injected as well and the guest keeps no held state
