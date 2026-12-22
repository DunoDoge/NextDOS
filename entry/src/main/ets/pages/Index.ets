import { hilog } from '@kit.PerformanceAnalysisKit';
import { common } from '@kit.AbilityKit';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { display, KeyboardAvoidMode, LayeredDrawableDescriptor, window } from '@kit.ArkUI';
import { KeyCode } from '@kit.InputKit';
import { privacyManager } from '@kit.AppGalleryKit';
import { DosEmulator } from '../model/DosEmulator';
import { DosKeyMap } from '../model/DosKeyMap';
import { CdImage, CdPick, CdStaged } from '../model/CdImage';
import { AppSettings } from '../model/AppSettings';
import { MountFolder, MountRecord } from '../model/MountFolder';
import { EmulatorScreen } from '../view/EmulatorScreen';
import { ControlKeyBar, controlCornerButton } from '../view/ControlKeyBar';
import { KeyboardPanel, KB_COMPACT_WIN_MAX_VP, KB_NATURAL_H_FULL,
  KB_NATURAL_H_COMPACT } from '../view/KeyboardPanel';
import { GamepadOverlay } from '../view/GamepadOverlay';
import { SettingsSheet } from '../view/SettingsSheet';

const TAG: string = 'NextDOS';
// 2in1 has a system window title bar: app actions become symbols beside the
// window three buttons; touch devices (phone/tablet) get the bottom
// Termux-style control key bar instead.
const IS_DESKTOP: boolean = deviceInfo.deviceType === '2in1';
// Boot warning toast delay: bootstrap resolves inside the aboutToAppear
// task chain, before the page attaches to the window, and a toast fired
// there is dropped silently (measured on emulator).
const BOOT_WARNING_TOAST_DELAY_MS: number = 2000;
// Docked keyboards split the window bottom-half only when it is at least
// this tall: every tablet (both orientations) and portrait phones qualify
// and get the natural wide deck; a landscape phone (~360vp tall) would
// leave half-height rows of ~20vp, so those go side-by-side instead.
const KB_BOTTOM_SPLIT_MIN_WIN_H: number = 550;
// IME field sentinel: one invisible char (zero-width space, untypeable from
// any keyboard and dropped by DosEmulator.charToKeyCode) held at the left
// edge of the field while it is focused. A soft-keyboard backspace on an
// EMPTY field produces no content change at all, so deletion would be
// structurally unreachable; deleting the sentinel IS that missing change
// event (see handleImeChange).
const IME_SENTINEL: string = '\u200B';

@Entry
@Component
struct Index {
  @State booted: boolean = false;
  @State paused: boolean = false;
  @State barExpanded: boolean = true;
  // Quick-menu popup anchored beside the settings entry button (touch).
  @State showMenu: boolean = false;
  // Settings half-modal sheet, shared by every device; one-way isShow with
  // onDisappear write-back (drag/ESC close never writes a one-way variable).
  @State showSettings: boolean = false;
  // Keyboard-reachable control panel (Ctrl+Alt+C). The guest owns Tab, the
  // direction keys and the Enter family, so a modal panel is the only place
  // where those keys may drive the app's own controls (see modalOpen).
  @State showActionSheet: boolean = false;
  // Highlighted row of the control panel, moved by handleActionPanelKey and
  // by a tap on a row (one cursor for pointer and keyboard).
  @State actionFocus: number = 0;
  // Host modifier latch for the Ctrl+Alt+C chord (see trackHostModifiers).
  private hostCtrlDown: boolean = false;
  private hostAltDown: boolean = false;
  @State folderMounted: boolean = false;
  @State mountBusy: boolean = false;
  // CD slot state, mirroring folderMounted/mountBusy: cdMounted drives both
  // the quick-menu row and the 2in1 title-bar glyph; cdBusy guards re-entry
  // while the picker/copy/injection chain is in flight (independent of
  // mountBusy: the C:/D: injections share one serialized type queue).
  @State cdMounted: boolean = false;
  @State cdBusy: boolean = false;
  // In-app full keyboard (touch devices): floats translucently over the
  // canvas (last child of the Stack, canvas keeps its size) or, when
  // settings.keyboardDocked is set, docks as an opaque deck over the bottom
  // half of the window with the canvas refit above it.
  @State keyboardVisible: boolean = false;
  // settings.keyboardDocked: last-used keyboard mode, persisted so the panel
  // reopens the same way; written through AppSettings so the @StorageLink
  // and the preferences store stay in sync.
  @StorageLink('settings.keyboardDocked') keyboardDocked: boolean = false;
  // settings.blockSoftKeyboard: when on, canvas taps never mount the IME
  // field, so the system soft keyboard stays down and text input goes
  // through the in-app keyboard instead.
  @StorageLink('settings.blockSoftKeyboard') blockSoftKeyboard: boolean = false;
  // settings.gamepad.hudOn: show the custom touch gamepad HUD. The layout is
  // persisted separately, so turning the HUD off never loses an arrangement.
  @StorageLink('settings.gamepad.hudOn') gamepadHudOn: boolean = false;
  // In-place HUD editor, entered from the settings sheet (which closes first
  // so the overlay is visible). Editing never injects guest keys.
  @State gamepadEditing: boolean = false;
  // Bumped on every engine reset so the HUD releases held keys; a reset boots
  // the guest with a fresh keyboard state and stale HUD presses would leak.
  @State emuSession: number = 0;
  // Text buffer of the invisible IME field (imeLayer), kept equal to the
  // field's live content on every change (controlled field: the TextArea
  // param must never lag the content, or a remount restores stale text and
  // the next diff fires phantom backspaces). imeLastBuffer mirrors it as
  // the diff baseline; both shrink back to the sentinel once it grows past
  // 128 chars.
  @State imeBuffer: string = '';
  private imeLastBuffer: string = '';
  // Timestamp of the last sentinel-only deletion accepted as a backstroke
  // (see handleImeChange): input methods report one backspace on an empty
  // field TWICE (composing-region clear, then the content delete itself),
  // both times as value === ''; without same-stroke dedup each physical
  // press would inject two guest DELs.
  private lastSentinelDelMs: number = 0;
  // True while the IME field holds focus; key events then bubble from it to
  // the root handler, which must skip them to avoid double injection.
  private imeFocused: boolean = false;
  // Window three-button rect in vp, refined via windowTitleButtonRectChange;
  // app symbols must stop short of it (left of the three buttons).
  @State titleBarHeight: number = 44;
  @State threeButtonWidth: number = 0;
  // 2in1 title-row app icon. Image cannot render the layered_image.json as a
  // plain Resource, and the single-layer media:icon this row used to reference
  // is gone from base/media (only phone-*dpi copies remain, which a 2in1
  // device cannot match), so the launcher icon is composited via
  // LayeredDrawableDescriptor (draw order: background, mask, foreground).
  private titleIcon: LayeredDrawableDescriptor | undefined = undefined;
  // Navigation gesture-indicator inset in vp for the bottom control overlay:
  // read from the window avoid area, refreshed via avoidAreaChange (rotation,
  // fold). Stays 0 when the window reports no indicator (2in1).
  @State navInsetVp: number = 0;
  // Window metrics in vp (0 until first read): the settings sheet clamps
  // its 520vp card to winWidthVp, and the docked keyboard split direction
  // follows winHeightVp (>= KB_BOTTOM_SPLIT_MIN_WIN_H stacks canvas above
  // a bottom-half deck; shorter landscape phones go side-by-side).
  // Refreshed via windowSizeChange on every device path — avoidAreaChange
  // proved NOT to fire on phone rotation, which left a stale portrait width
  // in the landscape sheet (measured on device).
  @State winWidthVp: number = 0;
  @State winHeightVp: number = 0;
  private emu: DosEmulator = new DosEmulator();
  private autoPaused: boolean = false;
  private mainWindow: window.Window | null = null;
  // Separate from mainWindow (only ever set on 2in1 by trackTitleButtons):
  // holds the touch-device window so the avoidAreaChange listener can be
  // detached in aboutToDisappear.
  private navIndicatorWindow: window.Window | null = null;

  aboutToAppear(): void {
    if (!IS_DESKTOP) {
      // RESIZE: when the soft keyboard pops up the page shrinks above it
      // (canvas + control bar stay visible) instead of the default OFFSET
      // panning the whole DOS view off-screen.
      this.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE);
    }
    this.initPrivacy();
    if (IS_DESKTOP) {
      this.trackTitleButtons();
      this.loadTitleIcon();
    } else {
      // The bottom overlay must clear the gesture-indicator area.
      this.trackNavIndicator();
    }
  }

  aboutToDisappear(): void {
    // Detach the avoid-area listener with the page: the window outlives the
    // component and the callback would otherwise write into a dead @State.
    if (this.navIndicatorWindow) {
      this.navIndicatorWindow.off('avoidAreaChange');
      this.navIndicatorWindow.off('windowSizeChange');
      this.navIndicatorWindow = null;
    }
  }

  private async boot(): Promise<void> {
    const ctx = getContext(this) as common.UIAbilityContext;
    const bootWarning: string = await this.emu.bootstrap(ctx);
    this.emu.start();
    this.booted = true;
    // Auto-mount may have restored the last session's folder via [autoexec].
    this.folderMounted = this.emu.isFolderMounted();
    this.cdMounted = this.emu.isCdMounted();
    if (bootWarning !== '') {
      // Deferred past first render, see BOOT_WARNING_TOAST_DELAY_MS.
      setTimeout(() => {
        this.showToast(bootWarning);
      }, BOOT_WARNING_TOAST_DELAY_MS);
    }
    hilog.info(0x0000, TAG, 'NextDOS booted');
  }

  /**
   * Privacy gate before the engine starts: consent lives in the AGC
   * standardized privacy dialog (module.json5 metadata appgallery_privacy_*),
   * never in a self-drawn dialog — AppGallery review rejects hosted apps that
   * render their own. Boot waits on the signing state the system manages.
   */
  private async initPrivacy(): Promise<void> {
    if (this.isPrivacySigned()) {
      this.boot();
      return;
    }
    const ctx = getContext(this) as common.UIAbilityContext;
    try {
      const consent: privacyManager.ConsentResult = await privacyManager.requestAppPrivacyConsent(ctx);
      if (this.isPrivacyAgreed(consent.results)) {
        this.boot();
      } else {
        // Refusal must not hold the app hostage: notify, then exit normally.
        this.showToast('未同意隐私政策，应用即将退出');
        setTimeout(() => {
          ctx.terminateSelf((err: BusinessError) => {
            if (err.code) {
              hilog.error(0x0000, TAG, 'terminateSelf failed: %{public}d', err.code);
            }
          });
        }, 1600);
      }
    } catch (error) {
      // No privacy manager service (emulator, or hosting unreachable):
      // boot anyway so development keeps working; store installs always get
      // the system dialog because the hosted service is mandatory there.
      const err = error as BusinessError;
      hilog.error(0x0000, TAG, 'privacy service unavailable (%{public}d): %{public}s, booting anyway', err.code, err.message);
      this.boot();
    }
  }

  // Full-mode agreement on the hosted privacy statement; DISAGREED and the
  // re-sign-required state (agreement updated) both count as unsigned.
  private isPrivacyAgreed(results: privacyManager.AppPrivacyResult[]): boolean {
    for (let i = 0; i < results.length; i++) {
      if (results[i].type === privacyManager.AppPrivacyType.PRIVACY_AGREEMENT &&
        results[i].result === privacyManager.AppPrivacyResultType.FULL_MODE_AGREED) {
        return true;
      }
    }
    return false;
  }

  private isPrivacySigned(): boolean {
    try {
      return this.isPrivacyAgreed(privacyManager.getAppPrivacyResult());
    } catch (error) {
      // Service missing (emulator): treated as unsigned; the consent request
      // then fails the same way and boots with a log.
      return false;
    }
  }

  private async trackTitleButtons(): Promise<void> {
    try {
      this.mainWindow = await window.getLastWindow(getContext(this));
      this.updateTitleButtonRect();
      this.mainWindow.on('windowTitleButtonRectChange', () => {
        this.updateTitleButtonRect();
      });
      this.mainWindow.on('windowSizeChange', () => {
        this.updateTitleButtonRect();
      });
    } catch (error) {
      hilog.error(0x0000, TAG, 'get main window failed: %{public}s', JSON.stringify(error));
    }
  }

  private updateTitleButtonRect(): void {
    if (!this.mainWindow) {
      return;
    }
    try {
      // 2in1 windows are free-resizable: track the width too so the
      // settings card clamps on narrow desktop windows.
      this.winWidthVp = this.getUIContext().px2vp(
        this.mainWindow.getWindowProperties().windowRect.width);
      const rect = this.mainWindow.getTitleButtonRect();
      this.threeButtonWidth = this.getUIContext().px2vp(rect.width);
      // Prefer the standard title bar height (37-112vp) so the row does not
      // hug the window top; fall back to the three-button rect height.
      const decorHeight = this.mainWindow.getWindowDecorHeight();
      if (decorHeight >= 37 && decorHeight <= 112) {
        this.titleBarHeight = decorHeight;
      } else if (rect.height > 0) {
        this.titleBarHeight = this.getUIContext().px2vp(rect.height);
      }
    } catch (error) {
      hilog.error(0x0000, TAG, 'get title button rect failed: %{public}s', JSON.stringify(error));
    }
  }

  /**
   * Touch devices: track the navigation gesture-indicator avoid area so the
   * bottom control overlay keeps clear of it (edge-to-edge layout extends
   * behind the hidden indicator). Re-read on avoidAreaChange, which also
   * covers rotation and fold changes.
   */
  private async trackNavIndicator(): Promise<void> {
    try {
      const win = await window.getLastWindow(getContext(this));
      this.navIndicatorWindow = win;
      this.updateNavInset();
      this.updateWindowMetrics();
      win.on('avoidAreaChange', (data: window.AvoidAreaOptions) => {
        if (data.type === window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR) {
          this.updateNavInset();
        }
      });
      // Rotation does not reliably fire avoidAreaChange (the indicator
      // inset can be identical in both orientations); windowSizeChange is
      // the authoritative signal for the sheet clamp and the docked-split
      // direction.
      win.on('windowSizeChange', () => {
        this.updateWindowMetrics();
      });
    } catch (error) {
      // No usable window (unexpected on touch devices): keep the inset at 0;
      // the overlay padding still holds its own floor.
      hilog.error(0x0000, TAG, 'get window for nav indicator failed: %{public}s', JSON.stringify(error));
    }
  }

  private updateNavInset(): void {
    if (!this.navIndicatorWindow) {
      return;
    }
    try {
      const area = this.navIndicatorWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      // Guard density: a failed lookup must yield 0, not NaN — Math.max(NaN)
      // would poison the padding floor in controlOverlay.
      const density: number = display.getDefaultDisplaySync().densityPixels;
      this.navInsetVp = density > 0 ? area.bottomRect.height / density : 0;
    } catch (error) {
      hilog.error(0x0000, TAG, 'read nav indicator area failed: %{public}s', JSON.stringify(error));
    }
  }

  /** Refreshes winWidthVp / winHeightVp from the live window
   * rect. Called on windowSizeChange (rotation, fold, free resize) and once
   * at listener setup; a stale width here visibly breaks the settings sheet
   * clamp and the docked-split direction. */
  private updateWindowMetrics(): void {
    if (!this.navIndicatorWindow) {
      return;
    }
    try {
      const rect = this.navIndicatorWindow.getWindowProperties().windowRect;
      const density: number = display.getDefaultDisplaySync().densityPixels;
      if (density <= 0) {
        return;
      }
      this.winWidthVp = rect.width / density;
      this.winHeightVp = rect.height / density;
    } catch (error) {
      hilog.error(0x0000, TAG, 'read window metrics failed: %{public}s', JSON.stringify(error));
    }
  }

  onPageHide(): void {
    if (!this.emu.isPaused()) {
      this.emu.pause();
      this.autoPaused = true;
      this.paused = true;
    }
  }

  onPageShow(): void {
    if (this.autoPaused) {
      this.emu.resume();
      this.autoPaused = false;
      this.paused = false;
    }
  }

  /**
   * True only while the invisible IME field is mounted AND holds focus: only
   * then do its own handlers run, and only then must the root keep out of the
   * way. The mount half is load-bearing — the field can be unmounted
   * (blockSoftKeyboard, in-app keyboard) without a guaranteed onBlur, and a
   * stuck focus flag would silently drop every hardware key at the root.
   */
  private imeFieldActive(): boolean {
    return this.imeFocused && !this.blockSoftKeyboard && !this.keyboardVisible &&
      !this.gamepadEditing;
  }

  /**
   * True while an overlay owns the keyboard: the settings sheet and the quick
   * menu keep their keys instead of letting them reach the guest running behind
   * the overlay. Consulted by every hardware-key injection path.
   */
  private modalOpen(): boolean {
    return this.showSettings || this.showMenu || this.showActionSheet;
  }

  /**
   * The host chord that hands the keyboard back to the app: Ctrl+Alt+C. The
   * guest owns Tab, the direction keys and the Enter family, and every
   * touch-only chrome button is tabIndex(-1), so without an explicit entry the
   * app's own controls are unreachable from a keyboard (issue #3). Ctrl+Alt+
   * letter is rare in DOS software, unlike Ctrl+letter, Alt+letter, F1..F12,
   * Tab or the arrows; the Meta key would have been free in the guest but the
   * 2in1 system launcher consumes it first. The modifiers come from
   * trackHostModifiers, not getModifierKeyState (see there).
   */
  private isChromeChord(event: KeyEvent): boolean {
    return event.keyCode === KeyCode.KEYCODE_C && this.hostCtrlDown && this.hostAltDown;
  }

  /**
   * Tracks Ctrl/Alt from the same key stream the chord is read on. KeyEvent's
   * getModifierKeyState is optional and reported false for every key under
   * injected input on device (probe: ctrl/alt make arrived, modifiers.state
   * stayed false), so it cannot be the source of truth; both handlers call
   * this before the modal check, which keeps the flags correct even while an
   * overlay owns the keyboard. Root onBlur clears them, because a modifier
   * released while another window had focus never delivers its key-up here.
   */
  private trackHostModifiers(event: KeyEvent): void {
    const down: boolean = event.type === KeyType.Down;
    switch (event.keyCode) {
      case KeyCode.KEYCODE_CTRL_LEFT:
      case KeyCode.KEYCODE_CTRL_RIGHT:
        this.hostCtrlDown = down;
        break;
      case KeyCode.KEYCODE_ALT_LEFT:
      case KeyCode.KEYCODE_ALT_RIGHT:
        this.hostAltDown = down;
        break;
      default:
        break;
    }
  }

  private handleChromeChord(event: KeyEvent): boolean {
    this.trackHostModifiers(event);
    if (!this.booted || !this.isChromeChord(event)) {
      return false;
    }
    if (event.type === KeyType.Down && !this.modalOpen()) {
      // Same modal contract as the quick menu and the settings sheet: the
      // panel owns the keyboard, so a key held behind it must be released.
      this.emu.releaseAllKeys();
      this.actionFocus = 0;
      this.showActionSheet = true;
    }
    return true;
  }

  private handleKey(event: KeyEvent): void {
    if (!this.booted) {
      return;
    }
    if (event.type !== KeyType.Down && event.type !== KeyType.Up) {
      return;
    }
    if (this.modalOpen()) {
      return;
    }
    // While the active IME field holds focus its key events bubble up to the
    // root; the field's own handlers already forward them (handleImeKeyEvent
    // and the content diff), so injecting here would double every keystroke.
    if (this.imeFieldActive()) {
      return;
    }
    if (!DosKeyMap.isInjectable(event.keyCode)) {
      hilog.info(0x0000, TAG, 'key dropped: %{public}d', event.keyCode);
      return;
    }
    this.emu.injectKey(event.keyCode, event.type === KeyType.Down);
  }

  /**
   * Injects the guest-owned keys at the onKeyPreIme stage and consumes them,
   * because onKeyEvent cannot consume anything: the framework would still run
   * focus traversal and button activation afterwards. Tab never reaches
   * onKeyEvent at all (measured on device: the callback is not invoked for it),
   * so without this the guest silently loses command line completion; the
   * direction keys do arrive, but they also move focus onto the corner chrome,
   * and the next Enter then activates that button instead of executing the
   * guest command. The IME field passes allowActivation=false so its Enter
   * stays on the content-diff path (soft keyboard and hardware Enter behave
   * identically); the root has no diff path and consumes the Enter family too.
   */
  private injectGuestOwnedKey(event: KeyEvent, allowActivation: boolean): boolean {
    if (!this.booted) {
      return false;
    }
    if (event.type !== KeyType.Down && event.type !== KeyType.Up) {
      return false;
    }
    if (!DosKeyMap.isTraversalKey(event.keyCode) &&
      !(allowActivation && DosKeyMap.isActivationKey(event.keyCode))) {
      return false;
    }
    // Tab's platform key-up never arrives (DosKeyMap.needsSynthesizedKeyUp):
    // without our own break the guest typematic re-runs completion forever.
    if (DosKeyMap.needsSynthesizedKeyUp(event.keyCode)) {
      this.emu.injectKey(event.keyCode, event.type === KeyType.Down);
      if (event.type === KeyType.Down) {
        this.emu.injectKey(event.keyCode, false);
      }
      return true;
    }
    this.emu.injectKey(event.keyCode, event.type === KeyType.Down);
    return true;
  }

  /**
   * Forwards IME field content changes to the guest as keystrokes. System
   * soft keyboards do not deliver key events, only committed/composing
   * text, so the old vs. new buffer content is diffed: deleted characters
   * become backspace presses (serialized on the same queue as typed text,
   * see DosEmulator.backspaceIntoGuest), inserted text is typed with the
   * paced down/up pairs of DosEmulator.typeIntoGuest (which maps every
   * printable ASCII char).
   *
   * Two invariants make the two input channels compose (the in-app
   * KeyboardPanel and hardware keys inject scancodes directly and never
   * touch this buffer): the baseline always equals the live field content
   * — imeBuffer is written on every change, so a field remount restores
   * exactly what the diff remembers — and a deletion counts guest DELs
   * 1:1 regardless of which channel typed the characters. The sentinel
   * seeded at focus (see imeLayer) guarantees the never-empty field, so
   * backspacing past everything the IME typed still reports a change and
   * deletes guest characters typed through the other channels.
   */
  private handleImeChange(value: string): void {
    const prev: string = this.imeLastBuffer;
    if (value === prev) {
      return;
    }
    const minLen: number = Math.min(prev.length, value.length);
    let prefix: number = 0;
    while (prefix < minLen && prev.charAt(prefix) === value.charAt(prefix)) {
      prefix++;
    }
    let suffix: number = 0;
    while (suffix < minLen - prefix &&
      prev.charAt(prev.length - 1 - suffix) === value.charAt(value.length - 1 - suffix)) {
      suffix++;
    }
    const deleted: number = prev.length - prefix - suffix;
    const inserted: string = value.substring(prefix, value.length - suffix);
    this.imeLastBuffer = value;
    this.imeBuffer = value;
    if (deleted > 32) {
      // Selection-wide wipe (select-all / programmatic clear), not typing:
      // swallow it instead of flooding the guest with backspaces.
      this.reseedSentinel(value);
      return;
    }
    let dels: number = deleted;
    if (prev.startsWith(IME_SENTINEL)) {
      // prev carries the sentinel; losing it is not a guest character. The
      // sentinel-only field is the one case where its loss can mean a
      // backstroke: as a PURE deletion (value === '') it is exactly the
      // soft-keyboard backspace on an otherwise empty field, which must
      // still delete guest characters typed through the other channels.
      // With inserted text alongside (the caret sat before the sentinel, or
      // the IME replaced the whole content) the loss is typing collateral:
      // keying the backstroke on prev's shape alone fired a phantom DEL on
      // the first soft-keyboard character after a fresh focus, eating the
      // last character typed through the in-app panel.
      if (prev.length === 1) {
        if (value === '') {
          // Same-stroke dedup: the second '' of an IME's double report
          // arrives within a frame or two of the first. Human repeat
          // presses are an order of magnitude slower, so a short window
          // swallows the echo without eating real fast backspacing.
          const now: number = Date.now();
          if (now - this.lastSentinelDelMs <= 80) {
            dels = 0;
          } else {
            dels = 1;
            this.lastSentinelDelMs = now;
          }
        } else {
          dels = 0;
        }
      } else if (!value.startsWith(IME_SENTINEL)) {
        dels = deleted - 1;
      }
    }
    if (dels > 0) {
      this.emu.backspaceIntoGuest(dels);
    }
    if (inserted.length > 0) {
      this.emu.typeIntoGuest(inserted);
    }
    this.reseedSentinel(value);
    if (value.length > 128) {
      // Keep the invisible buffer small; the diff restarts from the
      // sentinel. imeLastBuffer goes first so the onChange this program-
      // matic write may trigger finds the baseline already equal.
      this.imeLastBuffer = IME_SENTINEL;
      this.imeBuffer = IME_SENTINEL;
    }
  }

  /** Restores the sentinel when a change emptied the field, keeping the
   * never-empty invariant (and the baseline in step with the param write,
   * so the onChange the write itself may fire exits on value === prev). */
  private reseedSentinel(value: string): void {
    if (value === '') {
      this.imeLastBuffer = IME_SENTINEL;
      this.imeBuffer = IME_SENTINEL;
    }
  }

  /**
   * Hardware-key events that arrive while the IME field is focused (e.g. a
   * Bluetooth keyboard on a phone). Text-producing keys are already forwarded
   * through the content diff and must not be injected here; everything else
   * keeps the direct injection path.
   */
  private handleImeKeyEvent(event: KeyEvent): void {
    if (!this.booted) {
      return;
    }
    if (event.type !== KeyType.Down && event.type !== KeyType.Up) {
      return;
    }
    if (this.modalOpen()) {
      return;
    }
    if (DosKeyMap.isImeHandled(event.keyCode)) {
      // Text keys (and DEL, which edits the field content) are delivered by
      // the content diff. The direct-injection case below is a belt for a
      // baseline that predates the sentinel seeding: with the sentinel the
      // buffer is never empty while focused, so a DEL always produces a
      // content change. Double injection must never happen here.
      if ((event.keyCode === KeyCode.KEYCODE_DEL || event.keyCode === KeyCode.KEYCODE_FORWARD_DEL) &&
        this.imeLastBuffer.length === 0 && event.type === KeyType.Down) {
        this.emu.injectKey(event.keyCode, true);
        this.emu.injectKey(event.keyCode, false);
      }
      return;
    }
    if (!DosKeyMap.isInjectable(event.keyCode)) {
      hilog.info(0x0000, TAG, 'ime key dropped: %{public}d', event.keyCode);
      return;
    }
    this.emu.injectKey(event.keyCode, event.type === KeyType.Down);
  }

  /**
   * Shared tail of both mount paths (fresh pick + re-mount last): flips the
   * mounted flag, resyncs paused after a mount-triggered reset() (the sheet's
   * onRestarted callback only covers the sheet's own restart row), and toasts
   * how the mount was applied.
   */
  private applyMountResult(dir: string, restarted: boolean): void {
    this.folderMounted = true;
    if (restarted) {
      // mountFolder's internal reset() path (non-ASCII dir) reboots the guest
      // keyboard; the HUD must drop its latched keys like every other reset.
      this.emuSession++;
      this.paused = false;
    }
    this.showToast(restarted ? 'C: 已挂载 ' + dir + '（已重启模拟器）' : 'C: 已挂载 ' + dir);
  }

  /**
   * C: mount toggle. Unmounting only ends this session's mount (the record
   * stays for auto-mount); mounting opens the system folder picker so ANY
   * accessible folder can be chosen, persists its grant for auto-mount and
   * records it into the recent-mount MRU. A non-ASCII path applies through
   * an engine restart inside mountFolder (the injection cannot type it), so
   * the paused flag is resynced afterwards.
   */
  private async handleMountButton(): Promise<void> {
    if (!this.booted) {
      this.showToast('模拟器启动中，请稍候');
      return;
    }
    if (this.mountBusy) {
      return;
    }
    this.mountBusy = true;
    try {
      if (this.folderMounted) {
        await this.emu.unmountFolder();
        this.folderMounted = false;
        this.showToast('C: 目录已卸载');
      } else {
        const ctx = getContext(this) as common.UIAbilityContext;
        const picked: MountRecord | null = await MountFolder.pickMountFolder(ctx);
        if (picked === null) {
          // Picker cancelled: nothing mounted, no error.
          return;
        }
        MountFolder.verifyAccess(picked.dir);
        const restarted: boolean = await this.emu.mountFolder(picked.dir, picked.uri);
        this.applyMountResult(picked.dir, restarted);
      }
    } catch (error) {
      const err = error as BusinessError;
      this.showToast('挂载失败: ' + err.message);
      hilog.error(0x0000, TAG, 'mount folder failed: %{public}s', err.message);
    } finally {
      this.mountBusy = false;
    }
  }

  /**
   * One-tap re-mount of the last mounted folder (quick menu row): re-activates
   * the persisted picker grant first, then mounts. A folder the system no
   * longer grants access to fails here and must be re-picked.
   */
  private async handleMountLastButton(): Promise<void> {
    if (!this.booted) {
      this.showToast('模拟器启动中，请稍候');
      return;
    }
    if (this.mountBusy) {
      return;
    }
    this.mountBusy = true;
    try {
      await MountFolder.activateAccess(AppSettings.lastMountUri);
      MountFolder.verifyAccess(AppSettings.lastMountDir);
      const restarted: boolean = await this.emu.mountFolder(AppSettings.lastMountDir, AppSettings.lastMountUri);
      this.applyMountResult(AppSettings.lastMountDir, restarted);
    } catch (error) {
      const err = error as BusinessError;
      this.showToast('挂载失败: ' + err.message + '，请重新选择目录');
      hilog.error(0x0000, TAG, 'mount last folder failed: %{public}s', err.message);
    } finally {
      this.mountBusy = false;
    }
  }

  /**
   * CD quick entry: picks + stages an image into the sandbox slot, then
   * mounts it as guest D:. The engine is the final judge of the image, so
   * the toasts stay honest: .iso/.bin/.img with a sniffed ISO9660 PVD say
   * mounted, a missed sniff says format-uncertain, and cue sheets always
   * use the neutral wording (their engine-side failures, e.g. bad TRACK
   * syntax, are only visible inside the guest). cdMounted has two explicit
   * write-back points (mount/unmount), like folderMounted — missing one
   * would deadlock the toggle and re-mount onto an already-mounted D:.
   */
  private async handleCdButton(): Promise<void> {
    if (!this.booted) {
      this.showToast('模拟器启动中，请稍候');
      return;
    }
    if (this.cdBusy) {
      return;
    }
    this.cdBusy = true;
    try {
      if (this.cdMounted) {
        // Unmount keystrokes first, then wipe the slot: the staged files
        // must outlive the `mount -u d` injection (unmountCd awaits it).
        await this.emu.unmountCd();
        this.cdMounted = false;
        try {
          CdImage.clearSlot(getContext(this) as common.UIAbilityContext);
        } catch (error) {
          const err = error as BusinessError;
          hilog.error(0x0000, TAG, 'clear cd slot failed: %{public}s', err.message);
        }
        this.showToast('D: 已卸载');
      } else {
        const ctx = getContext(this) as common.UIAbilityContext;
        const picked: CdPick | null = await CdImage.pick(ctx);
        if (picked === null) {
          // Picker cancelled: nothing staged, and no copy toast was shown.
          return;
        }
        this.showToast('正在复制镜像，请稍候…');
        const staged: CdStaged = await CdImage.stage(picked, ctx);
        await this.emu.mountCd(staged);
        this.cdMounted = true;
        if (staged.isCue) {
          this.showToast('已尝试挂载 ' + staged.name + '，请在 DOS 中确认 D:（cue 音轨由 guest 加载）');
        } else if (staged.pvdOk) {
          this.showToast('D: 已挂载 ' + staged.name);
        } else {
          this.showToast('镜像格式存疑，已尝试挂载，请在 DOS 中确认 D:');
        }
      }
    } catch (error) {
      const err = error as BusinessError;
      // A failed stage must not strand half-copied track files (hundreds of
      // MB) in the slot: while cdMounted is false nothing is mounted, so a
      // best-effort wipe before reporting is always safe, and mountCd has
      // rolled its persistence back, so nothing points at the wiped files.
      if (!this.cdMounted) {
        try {
          CdImage.clearSlot(getContext(this) as common.UIAbilityContext);
        } catch (cleanError) {
          const cleanErr = cleanError as BusinessError;
          hilog.error(0x0000, TAG, 'cd slot cleanup failed: %{public}s', cleanErr.message);
        }
      }
      this.showToast('光盘挂载失败: ' + err.message);
      hilog.error(0x0000, TAG, 'cd mount failed: %{public}s', err.message);
    } finally {
      this.cdBusy = false;
    }
  }

  private showToast(message: string): void {
    this.getUIContext().getPromptAction().showToast({ message: message });
  }

  private openSettings(): void {
    // Opening settings always ends an in-place HUD edit; the sheet may toggle
    // the HUD off, and a stale editing flag would remount straight into the
    // editor on the next open.
    this.gamepadEditing = false;
    // The sheet declines every injection path (modalOpen), so keys stuck
    // in the guest must be released as it opens.
    this.emu.releaseAllKeys();
    this.showSettings = true;
  }

  /** Settings row 编辑虚拟按键: close the sheet, make sure the HUD is on, then
   * enter the in-place editor over the live canvas. The in-app keyboard is
   * hidden so the HUD's bottom panel cannot fight the deck. */
  private enterGamepadEdit(): void {
    this.showSettings = false;
    this.keyboardVisible = false;
    // Drop any IME focus: a tap may have raised the system soft keyboard, and
    // it must not squeeze the canvas under the editor.
    try {
      this.getUIContext().getFocusController().clearFocus();
    } catch (error) {
      hilog.error(0x0000, TAG, 'clear focus failed: %{public}s', JSON.stringify(error));
    }
    AppSettings.setGamepadHudOn(true);
    this.gamepadEditing = true;
  }

  /**
   * Shows/hides the in-app full keyboard. Opening also clears any field
   * focus: a tap may have focused the invisible IME field and its soft
   * keyboard must not stack over the panel (unmounting imeLayer below
   * blurs it; clearFocus is the belt to that braces).
   */
  private toggleKeyboard(): void {
    this.keyboardVisible = !this.keyboardVisible;
    if (this.keyboardVisible) {
      try {
        this.getUIContext().getFocusController().clearFocus();
      } catch (error) {
        hilog.error(0x0000, TAG, 'clear focus failed: %{public}s', JSON.stringify(error));
      }
    }
  }

  /** Swaps the keyboard between floating and docked. Must go through the
   * setter (not a direct @StorageLink write) so the choice persists; the
   * layout branch swap remounts the panel, whose aboutToDisappear releases
   * any latched modifier. */
  private toggleKeyboardMode(): void {
    AppSettings.setKeyboardDocked(!this.keyboardDocked);
  }

  /** Settings sheet card width: the designed 520vp, or the window width
   * minus a 32vp margin on narrower windows (portrait phones, now that the
   * forced landscape is gone), where CENTER also degrades to the bottom
   * style. */
  private settingsSheetWidthVp(): number {
    if (this.winWidthVp <= 0) {
      return 520;
    }
    return Math.min(520, this.winWidthVp - 32);
  }

  @Builder
  settingsSheet() {
    SettingsSheet({
      onClose: () => {
        this.showSettings = false;
      },
      emu: this.emu,
      onRestarted: () => {
        // reset() boots the engine running; keep the pause flag in sync.
        this.emuSession++;
        this.paused = false;
      },
      onEditGamepad: () => {
        this.enterGamepadEdit();
      }
    })
  }

  /**
   * Composite the launcher's layered icon for the 2in1 title row. Failure
   * leaves the slot empty: the row layout must not depend on the icon being
   * drawable.
   */
  private loadTitleIcon(): void {
    try {
      const resManager = this.getUIContext().getHostContext()?.resourceManager;
      const descriptor = resManager?.getDrawableDescriptor($r('app.media.layered_image').id);
      if (descriptor instanceof LayeredDrawableDescriptor) {
        this.titleIcon = descriptor;
      } else {
        hilog.error(0x0000, TAG, 'title icon resource is not a layered drawable');
      }
    } catch (error) {
      hilog.error(0x0000, TAG, 'load title icon failed: %{public}s', JSON.stringify(error));
    }
  }

  /**
   * 2in1 title row, drawn in place of the hidden system title bar. The app
   * icon and name sit top-left; symbol buttons are right-aligned and reserve
   * the system three-button rect, so they sit left of minimize/maximize/close
   * without overlapping. Inlined buttons (no @Builder wrapper): @Builder
   * by-value params are captured once and don't refresh when the @State icon
   * changes.
   */
  @Builder
  desktopTitleBar() {
    Row() {
      Image(this.titleIcon)
        .width(20)
        .height(20)
        .borderRadius(4)
      Text('NextDOS')
        .fontSize(15)
        .fontColor('#FFFFFF')
        .margin({ left: 8 })
      Blank()
      Row({ space: 4 }) {
        Column() {
          SymbolGlyph(this.paused ? $r('sys.symbol.play_fill') : $r('sys.symbol.pause'))
            .fontSize(18)
            .fontColor(['#FFFFFF'])
        }
        .width(36)
        .height(30)
        .justifyContent(FlexAlign.Center)
        .borderRadius(6)
        .hoverEffect(HoverEffect.Highlight)
        .tabIndex(-1)
        .onClick(() => {
          this.emu.togglePause();
          this.paused = this.emu.isPaused();
        })

        Column() {
          SymbolGlyph($r('sys.symbol.arrow_clockwise'))
            .fontSize(18)
            .fontColor(['#FFFFFF'])
        }
        .width(36)
        .height(30)
        .justifyContent(FlexAlign.Center)
        .borderRadius(6)
        .hoverEffect(HoverEffect.Highlight)
        .tabIndex(-1)
        .onClick(() => {
          this.emu.reset();
          this.emuSession++;
          this.paused = false;
        })

        Column() {
          SymbolGlyph(this.folderMounted ? $r('sys.symbol.folder_fill') : $r('sys.symbol.folder'))
            .fontSize(18)
            .fontColor(['#FFFFFF'])
        }
        .width(36)
        .height(30)
        .justifyContent(FlexAlign.Center)
        .borderRadius(6)
        .hoverEffect(HoverEffect.Highlight)
        .tabIndex(-1)
        .onClick(() => {
          this.handleMountButton();
        })

        // opticaldisc has no fill variant, so the mounted state rides on
        // minus_circle_fill instead — a pure-glyph title bar would
        // otherwise give no hint whether D: is mounted.
        Column() {
          SymbolGlyph(this.cdMounted ? $r('sys.symbol.minus_circle_fill') : $r('sys.symbol.opticaldisc'))
            .fontSize(18)
            .fontColor(['#FFFFFF'])
        }
        .width(36)
        .height(30)
        .justifyContent(FlexAlign.Center)
        .borderRadius(6)
        .hoverEffect(HoverEffect.Highlight)
        .tabIndex(-1)
        .onClick(() => {
          this.handleCdButton();
        })

        // Rightmost app symbol: the settings entry, opens the shared
        // half-modal settings sheet.
        Column() {
          SymbolGlyph($r('sys.symbol.gearshape'))
            .fontSize(18)
            .fontColor(['#FFFFFF'])
        }
        .width(36)
        .height(30)
        .justifyContent(FlexAlign.Center)
        .borderRadius(6)
        .hoverEffect(HoverEffect.Highlight)
        .tabIndex(-1)
        .onClick(() => {
          this.openSettings();
        })
      }
      // getTitleButtonRect reports the naked glyph box; the hover plates of
      // the three buttons extend ~40vp further left. Pad past the plates so a
      // visible gap stays between the app symbols and the system buttons.
      .margin({ right: this.threeButtonWidth + 72 })
    }
    .width('100%')
    .height(this.titleBarHeight)
    .padding({ left: 16, right: 4 })
    .backgroundColor('#000000')
  }

  // Quick-menu popup anchored beside the corner gear on touch devices:
  // pause / reset / mount quick controls, with the settings sheet entry as
  // the closing row.
  @Builder
  quickMenu() {
    Column() {
      Row({ space: 12 }) {
        SymbolGlyph(this.paused ? $r('sys.symbol.play_fill') : $r('sys.symbol.pause'))
          .fontSize(22)
          .fontColor(['#DDDDDD'])
        Text(this.paused ? '继续' : '暂停')
          .fontSize(16)
          .fontColor('#FFFFFF')
          .layoutWeight(1)
      }
      .width('100%')
      .height(40)
      .onClick(() => {
        this.emu.togglePause();
        this.paused = this.emu.isPaused();
      })

      Divider().color('#2A2A2E')

      Row({ space: 12 }) {
        SymbolGlyph($r('sys.symbol.arrow_clockwise'))
          .fontSize(22)
          .fontColor(['#DDDDDD'])
        Text('重启')
          .fontSize(16)
          .fontColor('#FFFFFF')
          .layoutWeight(1)
      }
      .width('100%')
      .height(40)
      .onClick(() => {
        this.emu.reset();
        this.emuSession++;
        this.paused = false;
      })

      Divider().color('#2A2A2E')

      Row({ space: 12 }) {
        SymbolGlyph(this.folderMounted ? $r('sys.symbol.folder_fill') : $r('sys.symbol.folder'))
          .fontSize(22)
          .fontColor(['#DDDDDD'])
        Text(this.folderMounted ? '卸载目录' : '挂载目录')
          .fontSize(16)
          .fontColor('#FFFFFF')
          .layoutWeight(1)
      }
      .width('100%')
      .height(40)
      .onClick(() => {
        this.handleMountButton();
      })

      // One-tap re-mount of the last mounted folder; only offered while C:
      // is free and a record exists. Values refresh on the next popup open
      // (showMenu re-render), so no extra state wiring is needed here.
      if (!this.folderMounted && AppSettings.lastMountDir !== '') {
        Divider().color('#2A2A2E')

        Row({ space: 12 }) {
          SymbolGlyph($r('sys.symbol.folder_fill'))
            .fontSize(22)
            .fontColor(['#DDDDDD'])
          Text('挂载上次目录')
            .fontSize(16)
            .fontColor('#FFFFFF')
            .layoutWeight(1)
        }
        .width('100%')
        .height(44)
        .onClick(() => {
          this.handleMountLastButton();
        })
      }

      Divider().color('#2A2A2E')

      Row({ space: 12 }) {
        SymbolGlyph(this.cdMounted ? $r('sys.symbol.minus_circle_fill') : $r('sys.symbol.opticaldisc'))
          .fontSize(22)
          .fontColor(['#DDDDDD'])
        Text(this.cdMounted ? '卸载光盘' : '挂载光盘')
          .fontSize(16)
          .fontColor('#FFFFFF')
          .layoutWeight(1)
      }
      .width('100%')
      .height(40)
      .onClick(() => {
        this.handleCdButton();
      })

      Divider().color('#2A2A2E')

      Row({ space: 12 }) {
        SymbolGlyph($r('sys.symbol.keyboard'))
          .fontSize(22)
          .fontColor(['#DDDDDD'])
        Text('释放所有按键')
          .fontSize(16)
          .fontColor('#FFFFFF')
          .layoutWeight(1)
      }
      .width('100%')
      .height(40)
      .onClick(() => {
        this.emu.releaseAllKeys();
      })

      Divider().color('#2A2A2E')

      Row({ space: 12 }) {
        SymbolGlyph($r('sys.symbol.gearshape'))
          .fontSize(22)
          .fontColor(['#DDDDDD'])
        Text('设置')
          .fontSize(16)
          .fontColor('#FFFFFF')
          .layoutWeight(1)
      }
      .width('100%')
      .height(40)
      .onClick(() => {
        this.showMenu = false;
        this.openSettings();
      })
    }
    .width(240)
    // Thin rows/padding on purpose: the bubble must stay short enough to
    // fit BELOW the chip even in a ~360vp-tall phone landscape with the
    // conditional 挂载上次目录 row — the system flips an oversized bubble
    // above its anchor, which reads as the menu popping the wrong way.
    .padding({ left: 14, right: 14, top: 6, bottom: 6 })
    // No background here on purpose: the native popup bubble paints
    // popupColor behind this content (and colors the arrow to match).
  }

  /** Panel width: the designed 360vp, clamped to the window like the
   * settings card so narrow portrait windows keep a margin. */
  private actionSheetWidthVp(): number {
    if (this.winWidthVp <= 0) {
      return 360;
    }
    return Math.min(360, this.winWidthVp - 32);
  }

  /** Rows the panel shows; the in-app keyboard toggle does not exist on 2in1
   * (the bottom quick bar owns it there). */
  private actionRowCount(): number {
    return IS_DESKTOP ? 6 : 7;
  }

  private actionIcon(index: number): Resource {
    switch (index) {
      case 0:
        return this.paused ? $r('sys.symbol.play_fill') : $r('sys.symbol.pause');
      case 1:
        return $r('sys.symbol.arrow_clockwise');
      case 2:
        return this.folderMounted ? $r('sys.symbol.folder_fill') : $r('sys.symbol.folder');
      case 3:
        return this.cdMounted ? $r('sys.symbol.minus_circle_fill') : $r('sys.symbol.opticaldisc');
      default:
        return index === 5 ? $r('sys.symbol.gearshape') : $r('sys.symbol.keyboard');
    }
  }

  private actionLabel(index: number): string {
    switch (index) {
      case 0:
        return this.paused ? '继续' : '暂停';
      case 1:
        return '重启模拟器';
      case 2:
        return '挂载 C: 目录';
      case 3:
        return '挂载 CD 映像';
      case 4:
        return '释放所有按键';
      case 5:
        return '设置';
      default:
        return '屏幕键盘';
    }
  }

  private moveActionFocus(delta: number): void {
    const count: number = this.actionRowCount();
    this.actionFocus = (this.actionFocus + delta + count) % count;
  }

  /**
   * Runs a panel row by index. Indices are the row order in actionSheet; the
   * panel keeps the shared modal contract, so the emulator keys are released
   * before actions that open another surface and the reset path bumps the
   * session exactly like the title-row button does.
   */
  private runAction(index: number): void {
    switch (index) {
      case 0:
        this.emu.togglePause();
        this.paused = this.emu.isPaused();
        break;
      case 1:
        this.showActionSheet = false;
        this.emu.reset();
        this.emuSession++;
        this.paused = false;
        break;
      case 2:
        this.showActionSheet = false;
        this.handleMountButton();
        break;
      case 3:
        this.showActionSheet = false;
        this.handleCdButton();
        break;
      case 4:
        this.emu.releaseAllKeys();
        break;
      case 5:
        this.showActionSheet = false;
        this.openSettings();
        break;
      case 6:
        this.showActionSheet = false;
        this.toggleKeyboard();
        break;
      default:
        break;
    }
  }

  /**
   * Panel keys, consumed at onKeyPreIme. The selection is app-driven rather
   * than framework focus: on device the sheet's rows never actually held focus
   * (requestFocus in onAppear left Enter inert), and the root already sees
   * every key, so this is deterministic and testable. Only the keys the panel
   * uses are consumed; the remaining keys are declined by modalOpen afterwards,
   * so the guest never sees them.
   */
  private handleActionPanelKey(event: KeyEvent): boolean {
    if (!this.showActionSheet) {
      return false;
    }
    const down: boolean = event.type === KeyType.Down;
    switch (event.keyCode) {
      case KeyCode.KEYCODE_DPAD_UP:
        if (down) {
          this.moveActionFocus(-1);
        }
        return true;
      case KeyCode.KEYCODE_DPAD_DOWN:
      case KeyCode.KEYCODE_TAB:
        if (down) {
          this.moveActionFocus(1);
        }
        return true;
      case KeyCode.KEYCODE_ENTER:
      case KeyCode.KEYCODE_NUMPAD_ENTER:
      case KeyCode.KEYCODE_SPACE:
        if (down) {
          this.runAction(this.actionFocus);
        }
        return true;
      case KeyCode.KEYCODE_ESCAPE:
        if (down) {
          this.showActionSheet = false;
        }
        return true;
      default:
        return false;
    }
  }

  /**
   * One control-panel row. The highlight follows `actionFocus`, the same value
   * the key handler moves, so the pointer and the keyboard share one cursor;
   * the inner Row keeps the quick-menu look.
   */
  @Builder
  actionRow(index: number) {
    Row({ space: 12 }) {
      // Icon and label are read HERE, not passed in as arguments: a @Builder
      // argument is evaluated when the enclosing branch runs, so a row built
      // from arguments kept stale text after the state changed (measured on
      // device: pausing left the row reading 暂停 while the title bar already
      // showed the resume glyph). Expressions inside the builder re-evaluate
      // against their own dependencies.
      SymbolGlyph(this.actionIcon(index))
        .fontSize(22)
        .fontColor(['#DDDDDD'])
      Text(this.actionLabel(index))
        .fontSize(16)
        .fontColor('#FFFFFF')
        .layoutWeight(1)
    }
    .width('100%')
    .height(44)
    .padding({ left: 12, right: 12 })
    .borderRadius(8)
    .backgroundColor(this.actionFocus === index ? '#33FFFFFF' : Color.Transparent)
    .onClick(() => {
      this.runAction(index);
    })
  }

  /**
   * Keyboard-reachable mirror of the chrome (Ctrl+Alt+C, issue #3). It is a
   * modal: while it is open `modalOpen()` makes every injection path decline,
   * so the guest cannot consume the keys the panel needs. Navigation is
   * handled in handleActionPanelKey; Esc and a tap outside close it.
   */
  @Builder
  actionSheet() {
    Column({ space: 2 }) {
      Row() {
        Text('按键面板')
          .fontSize(14)
          .fontColor('#9A9AA0')
          .layoutWeight(1)
        Text('Ctrl+Alt+C')
          .fontSize(12)
          .fontColor('#6E6E76')
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 2, bottom: 8 })

      this.actionRow(0)
      this.actionRow(1)
      this.actionRow(2)
      this.actionRow(3)
      this.actionRow(4)
      this.actionRow(5)
      if (!IS_DESKTOP) {
        this.actionRow(6)
      }
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 6, bottom: 12 })
  }

  // Standalone settings gear at the top-right corner, moved out of the
  // bottom overlay so crowded portrait bars keep full key width and the
  // menu stays reachable while the in-app keyboard is up. Anchors the quick
  // menu popup (opens downward). bindPopup only binds the bubble; the
  // anchor itself must flip the state (official PopupOptions pattern).
  // One-way show + onStateChange, never $$: the mask dismiss must write
  // false back or showMenu sticks true (gear dies, branch swaps resurrect
  // the popup on a fresh anchor). Native bubble: dark popupColor, plain
  // fade — no directional slide, the bubble sits below the chip (see
  // quickMenu for the fit constraint). The translucent plate keeps the
  // glyph readable over bright DOS content; the surrounding wrapper is
  // touch-transparent (see emulatorStack).
  @Builder
  gearMenuButton() {
    Column() {
      SymbolGlyph($r('sys.symbol.gearshape'))
        .fontSize(22)
        .fontColor(['#E6E6E6'])
    }
    .width(40)
    .height(40)
    .justifyContent(FlexAlign.Center)
    .borderRadius(20)
    // 50% of the quick-menu bubble tone: visibly a translucent plate on
    // bright DOS content, one family with the menu it opens.
    .backgroundColor('#801E1E22')
    // Touch-only chrome: reachable by tap and by assistive focus, but not
    // by Tab traversal, so a hardware keyboard never parks focus here and
    // swallows guest keys (Tab/Enter would activate the button instead).
    .tabIndex(-1)
    .onClick(() => {
      this.showMenu = !this.showMenu;
    })
    .bindPopup(this.showMenu, {
      builder: this.quickMenu(),
      placement: Placement.Bottom,
      popupColor: '#1E1E22',
      backgroundBlurStyle: BlurStyle.NONE,
      enableArrow: true,
      radius: 12,
      mask: { color: Color.Transparent },
      onStateChange: (event: PopupStateChangeParam) => {
        if (event.isVisible) {
          // The menu declines every injection path (modalOpen), so keys
          // stuck in the guest must be released as it opens.
          this.emu.releaseAllKeys();
        } else {
          this.showMenu = false;
        }
      },
      transition: TransitionEffect.OPACITY.animation({ duration: 180, curve: Curve.EaseOut })
    })
  }

  /**
   * In-app keyboard toggle for HUD mode. The bottom quick bar owns this glyph
   * everywhere else, but it is unmounted while the gamepad HUD is on (see
   * emulatorStack), so the same plate sits beside the gear instead and the
   * whole bottom band stays available to the HUD.
   */
  @Builder
  hudKeyboardButton() {
    Column() {
      SymbolGlyph($r('sys.symbol.keyboard'))
        .fontSize(22)
        .fontColor(['#E6E6E6'])
    }
    .width(40)
    .height(40)
    .justifyContent(FlexAlign.Center)
    .borderRadius(20)
    .backgroundColor('#801E1E22')
    .tabIndex(-1)
    .onClick(() => {
      this.toggleKeyboard();
    })
  }

  /**
   * Bottom overlay column floating over the canvas: HiSH-style borderless
   * control bar (expanded) or the keyboard/expand corner (collapsed; the
   * settings gear moved to the top-right corner chip, see gearMenuButton).
   * HitTestMode.None lets touches on the strips' empty areas fall through
   * to the canvas (DOS mouse) while keys keep their own handlers; the
   * expanded strip paints translucent black so the DOS screen stays
   * readable underneath while the keys render full-brightness white, the
   * collapsed corner is fully transparent. Both states carry the keyboard
   * toggle; in floating mode the panel overlays the canvas the same way
   * (never resizing the DOS picture), while the docked mode panel is mounted
   * below this Stack as its sibling (see build) and does resize it.
   */
  @Builder
  controlOverlay() {
    Column() {
      if (this.barExpanded) {
        Row({ space: 4 }) {
          ControlKeyBar({ emu: this.emu })
            .layoutWeight(1)

          Column({ space: 2 }) {
            Column() {
              SymbolGlyph($r('sys.symbol.keyboard'))
                .fontSize(22)
                .fontColor(['#E6E6E6'])
            }
            .width('100%')
            .height(40)
            .justifyContent(FlexAlign.Center)
            .tabIndex(-1)
            .onClick(() => {
              this.toggleKeyboard();
            })

            Column() {
              SymbolGlyph($r('sys.symbol.chevron_down'))
                .fontSize(22)
                .fontColor(['#E6E6E6'])
            }
            .width('100%')
            .height(40)
            .justifyContent(FlexAlign.Center)
            .tabIndex(-1)
            .onClick(() => {
              this.barExpanded = false;
            })
          }
          .width(44)
        }
        .width('100%')
        .padding(6)
        .backgroundColor('#CC000000')
        .hitTestBehavior(HitTestMode.None)
      } else {
        // Collapsed: keep the keyboard and expand buttons in the same
        // bottom-right corner. Fully transparent so the collapsed corner
        // floats on the canvas.
        Row() {
          Blank()
          Column({ space: 2 }) {
            controlCornerButton($r('sys.symbol.keyboard'), () => {
              this.toggleKeyboard();
            })

            controlCornerButton($r('sys.symbol.chevron_up'), () => {
              this.barExpanded = true;
            })
          }
          .width(44)
        }
        .width('100%')
        .padding(6)
        .backgroundColor(Color.Transparent)
        .hitTestBehavior(HitTestMode.None)
      }
    }
    .width('100%')
    // Keep the overlay above the gesture indicator: the reported avoid area
    // can be 0 while the system bars are hidden edge-to-edge (and 2in1 has
    // none), so hold a 28vp floor — store review requires controls to sit
    // >= 28vp above the navigation indicator. Applies to both bar states;
    // HitTestMode.None keeps the padded strip touch-transparent.
    .padding({ bottom: Math.max(this.navInsetVp, 28) })
    .hitTestBehavior(HitTestMode.None)
  }

  /**
   * Touch-device IME plumbing: a full-screen INVISIBLE TextArea floating over
   * the canvas. A tap anywhere on the DOS screen hits it like a normal input
   * box (focusOnTouch attaches the system input method and pops up the soft
   * keyboard), while HitTestMode.Transparent lets the same touch also reach
   * the EmulatorScreen underneath for mouse injection. Its content changes
   * are diffed into guest keystrokes (handleImeChange). Programmatic
   * requestFocus is deliberately NOT used: it focuses the box but does not
   * attach it to the input method service, so the keyboard never rises.
   * Unmounted entirely while the in-app keyboard is up or when the
   * blockSoftKeyboard setting opts out of the system input method.
   */
  @Builder
  imeLayer() {
    TextArea({ text: this.imeBuffer })
      .width('100%')
      .height('100%')
      .opacity(0)
      .padding(0)
      .copyOption(CopyOptions.None)
      .hitTestBehavior(HitTestMode.Transparent)
      .onChange((value: string) => {
        this.handleImeChange(value);
      })
      .onFocus(() => {
        this.imeFocused = true;
        // Sentinel epoch (see IME_SENTINEL): while focused the field must
        // never be empty, or a soft-keyboard backspace edits nothing and
        // reports no change at all. Seeded only when empty — a refocused
        // field keeps its content (and its sentinel) from the previous
        // session. The baseline goes first so the onChange the param write
        // may trigger exits on value === prev.
        if (this.imeBuffer === '') {
          this.imeLastBuffer = IME_SENTINEL;
          this.imeBuffer = IME_SENTINEL;
        }
      })
      .onBlur(() => {
        this.imeFocused = false;
      })
      // Tab must be injected before the focus stage consumes it (onKeyEvent
      // never sees it), and the direction keys must not move the caret or drive
      // traversal; Enter stays on the IME commit path below. The DEL family is
      // injected and CONSUMED here as well: with the field focused, hardware
      // key events are routed through the active input method, and a composing
      // IME swallows them (no content change reaches the field, nothing
      // reaches the guest — backspace died exactly there). Consuming the event
      // also keeps the field content untouched, so exactly one guest DEL per
      // press: the diff counts only soft-keyboard edits, and every channel's
      // delete decrements the guest by one. A modal keeps the keys, exactly as
      // on the root.
      .onKeyPreIme((event: KeyEvent): boolean => {
        if (this.handleChromeChord(event) || this.handleActionPanelKey(event)) {
          return true;
        }
        if (this.modalOpen()) {
          return false;
        }
        if (this.injectGuestOwnedKey(event, false)) {
          return true;
        }
        if ((event.keyCode === KeyCode.KEYCODE_DEL ||
          event.keyCode === KeyCode.KEYCODE_FORWARD_DEL) &&
          (event.type === KeyType.Down || event.type === KeyType.Up)) {
          this.emu.injectKey(event.keyCode, event.type === KeyType.Down);
          return true;
        }
        return false;
      })
      .onKeyEvent((event: KeyEvent) => {
        this.handleImeKeyEvent(event);
      })
  }

  /**
   * The single emulator surface stack, shared by every layout: canvas plus
   * the floating touch overlays (IME layer, control overlay, top-right gear
   * chip) plus the floating-mode keyboard branch. The docked deck instead
   * mounts as a LATER SIBLING inside the one content Flex (see build):
   * portrait stacks canvas above deck (50/50), landscape puts canvas left
   * and deck right, and the direction is a Flex attribute so the swap is a
   * relayout — never a re-branch. One render path only — EmulatorScreen
   * must stay a single instance across rotation and keyboard-mode changes.
   */
  @Builder
  emulatorStack() {
    // On-screen overlays float over the DOS screen so they never squeeze
    // the emulator canvas: the Termux control bar is one bottom-anchored
    // column with its own chevron toggle, and the in-app KeyboardPanel in
    // floating mode overlays the bottom edge the same way (see
    // KeyboardPanel for the see-through and hit-test contract). While the
    // panel is up (or the blockSoftKeyboard setting is on) the IME field
    // stays unmounted so a canvas tap can never summon the system
    // keyboard over the panel.
    Stack({ alignContent: Alignment.Bottom }) {
      EmulatorScreen({ emu: this.emu })
      if (!IS_DESKTOP) {
        // While the panel is up (or the blockSoftKeyboard setting is on, or
        // the HUD layout editor owns the screen) the IME field stays
        // unmounted so a canvas tap can never summon the system keyboard:
        // the editor has no text input of its own and a blank-canvas tap
        // there is layout navigation, not typing (imeFieldActive mirrors
        // this mount condition).
        if (!this.blockSoftKeyboard && !this.keyboardVisible && !this.gamepadEditing) {
          this.imeLayer()
        }
        // The quick key bar is unmounted while the gamepad HUD is on: its
        // Esc/Tab/Ctrl keys are bindable on the HUD itself, and its 120vp
        // bottom band was the only reason the HUD had to give up the lower
        // canvas. The keyboard toggle moves to the top-right cluster below.
        if (!this.keyboardVisible && !this.gamepadHudOn) {
          this.controlOverlay()
        }
        // Custom touch gamepad HUD. Kept mounted while the setting is on so
        // modal open/close never resets the user's arrangement; `active`
        // hides it and releases every held key under the keyboard deck,
        // settings sheet and quick menu. Sits above the control bar but below
        // the gear chip, which stays reachable in edit mode.
        if (this.gamepadHudOn) {
          GamepadOverlay({
            emu: this.emu,
            active: !this.keyboardVisible && !this.modalOpen(),
            editing: this.gamepadEditing,
            paused: this.paused,
            session: this.emuSession,
            // The bar is gone, so only the gesture-indicator clearance stays
            // out of the HUD's placement area.
            bottomReserve: this.keyboardBottomPadVp(),
            onExitEdit: () => {
              this.gamepadEditing = false;
            }
          })
        }
        // Top-right chip cluster: the HitTestMode.None wrapper leaves every
        // touch outside the chips to the DOS mouse, and it stays mounted
        // while the keyboard panel is up, unlike controlOverlay. 16vp keeps
        // the cluster clear of the window edges (the immersive bars are
        // hidden, so this is pure breathing room). With the HUD on the quick
        // bar is unmounted, so it carries the keyboard toggle in that mode;
        // it is hidden in edit mode to leave the 完成 button's corner free.
        Stack({ alignContent: Alignment.TopEnd }) {
          Row({ space: 8 }) {
            // Hidden under the settings sheet (the CENTER mask blocks it, so
            // it would only linger as a visual residue); NOT hidden under
            // the quick menu, whose bindPopup anchors on the neighbouring
            // gear chip and would jump if this slot unmounted.
            if (!IS_DESKTOP && this.gamepadHudOn && !this.gamepadEditing &&
              !this.showSettings) {
              this.hudKeyboardButton()
            }
            this.gearMenuButton()
          }
        }
        .width('100%')
        .height('100%')
        .padding({ top: 16, right: 16 })
        .hitTestBehavior(HitTestMode.None)
        // Floating mode: the same box as the docked bottom-half deck (half
        // the content height) so both modes show keys of the same size, with
        // a 20% black strip over the panel's 30% caps (contract in
        // KeyboardPanel): the picture stays readable beneath and default
        // hit testing eats taps between keys. Bottom padding holds the
        // gesture-indicator clearance.
        if (this.keyboardVisible && !this.keyboardDocked) {
          KeyboardPanel({
            emu: this.emu,
            fill: true,
            compact: this.floatingCompact(),
            targetH: this.floatingKeyboardHeightVp() - this.keyboardBottomPadVp(),
            onHide: () => {
              this.keyboardVisible = false;
            },
            onToggleMode: () => {
              this.toggleKeyboardMode();
            }
          })
            .width('100%')
            .height(this.floatingKeyboardHeightVp())
            .padding({ bottom: this.keyboardBottomPadVp() })
            .backgroundColor('#33000000')
        }
      }
      // Keyboard-reachable control panel (Ctrl+Alt+C). An in-page overlay on
      // purpose: a bindSheet takes key delivery away from the page (measured
      // on device: with the sheet open neither the sheet content nor the root
      // onKeyPreIme saw the direction keys), which would leave the panel
      // keyboard-dead. As a sibling inside the page Stack the root keeps
      // receiving every key and handleActionPanelKey drives the cursor, the
      // same way the guest-owned keys are handled on the canvas.
      if (this.showActionSheet) {
        // The dim and the outside-tap dismissal sit on the full-size Stack
        // rather than on a child scrim: an empty Column at 100% x 100%
        // paints nothing (measured on device, the canvas stayed undimmed),
        // while the Stack itself fills the canvas box for certain. Clicks do
        // not bubble in ArkUI, so the card consumes its own taps and only
        // the area around it closes the panel.
        Stack() {
          Column() {
            this.actionSheet()
          }
          .width(this.actionSheetWidthVp())
          .backgroundColor('#1E1E22')
          .borderRadius(16)
          .shadow(ShadowStyle.OUTER_FLOATING_MD)
          .onClick(() => {})
        }
        .width('100%')
        .height('100%')
        .alignContent(Alignment.Center)
        .backgroundColor('#66000000')
        .onClick(() => {
          this.showActionSheet = false;
        })
      }
    }
    .width('100%')
    .height('100%')
  }

  /** Docked-mode keyboard deck (the opaque split panel); the call site
   * sizes the wrapper (half the height in portrait, half the width in
   * landscape). The deck keeps its gesture-indicator bottom padding in
   * both directions. */
  @Builder
  dockedKeyboardPanel() {
    KeyboardPanel({
      emu: this.emu,
      docked: true,
      compact: this.dockedDeckCompact(),
      targetH: this.dockedDeckContentH(),
      onHide: () => {
        this.keyboardVisible = false;
      },
      onToggleMode: () => {
        this.toggleKeyboardMode();
      }
    })
      .padding({ bottom: this.keyboardBottomPadVp() })
      .backgroundColor('#1A1A20')
  }

  /** Docked split direction: bottom-half whenever the window is tall enough
   * for half-height keyboard rows — every tablet (both orientations) and
   * portrait phones, all giving the deck its natural wide-short shape.
   * Only short landscape phones (~360vp tall, half-height rows of ~20vp)
   * need the side-by-side split. False until the first window read; the
   * panel cannot be open that early. */
  private dockedBottomSplit(): boolean {
    return this.winHeightVp >= KB_BOTTOM_SPLIT_MIN_WIN_H;
  }

  /** Compact-layout predicate for the docked deck, judged by the DECK
   * width: half the window in the side-by-side split, the full width in
   * the bottom-half split. A 772vp landscape phone halves to a 386vp deck
   * that needs the compact rows exactly like a 360vp portrait phone; a
   * landscape tablet's 1000vp+ bottom deck keeps the full layout. False
   * until the first window read, matching the original window-width
   * guard. */
  private dockedDeckCompact(): boolean {
    if (this.winWidthVp <= 0) {
      return false;
    }
    const deckW: number = this.dockedBottomSplit() ? this.winWidthVp : this.winWidthVp / 2;
    return deckW < KB_COMPACT_WIN_MAX_VP;
  }

  /**
   * Floating keyboard box, aligned with the docked bottom-half deck on the
   * same window: the bottom split reserves half the content height for the
   * deck, so the floating strip does the same and the rows scale
   * identically. The panel's natural (scale-1) height is the floor — on a
   * short landscape window the half-window box would otherwise squeeze rows
   * below their base size.
   */
  private floatingKeyboardHeightVp(): number {
    const natural: number = this.floatingCompact()
      ? KB_NATURAL_H_COMPACT
      : KB_NATURAL_H_FULL;
    // The box includes the gesture-indicator padding, so the floor must too.
    return Math.max(this.winHeightVp / 2, natural + this.keyboardBottomPadVp());
  }

  /** Gesture-indicator clearance shared by both keyboard modes. */
  private keyboardBottomPadVp(): number {
    return Math.max(this.navInsetVp, 28);
  }

  /** Docked deck content height (its box minus the gesture padding): the
   * value the incoming deck scales its rows against on the very first frame,
   * before onAreaChange has measured it. */
  private dockedDeckContentH(): number {
    const box: number = this.dockedBottomSplit() ? this.winHeightVp / 2 : this.winHeightVp;
    return box - this.keyboardBottomPadVp();
  }

  /** Floating spans the full window, so its compact trigger is the window
   * width — the same deck width the docked bottom split sees on phones.
   * False until the first window read, matching dockedDeckCompact. */
  private floatingCompact(): boolean {
    return this.winWidthVp > 0 && this.winWidthVp < KB_COMPACT_WIN_MAX_VP;
  }

  build() {
    Column() {
      if (IS_DESKTOP) {
        this.desktopTitleBar()
      }

      // One content region, never re-branched: EmulatorScreen owns the
      // shared frame loop and must survive every layout transition
      // (see emulatorStack). An if/else here — one branch per split
      // direction — remounts the whole subtree on every docked rotation,
      // and the remount race between the old screen's stopFrameLoop and
      // the new screen's startFrameLoop killed the poll interval while
      // input kept flowing (frozen picture until the window rotated back).
      // The split direction is therefore a Flex ATTRIBUTE (in-place
      // relayout, children keep their identity), and the docked deck is a
      // conditional CHILD, never an ancestor of the canvas.
      Flex({
        direction: this.keyboardVisible && this.keyboardDocked && !this.dockedBottomSplit()
          ? FlexDirection.Row : FlexDirection.Column
      }) {
        // Canvas region. layoutWeight takes the main axis whichever way
        // the Flex points; the explicit 100% sizes fill the cross axis.
        Column() {
          this.emulatorStack()
        }
        .width('100%')
        .height('100%')
        .layoutWeight(1)

        // Docked deck (touch devices only). Tall windows: it sits BELOW
        // the canvas stack, whose layoutWeight yields it the bottom half —
        // onAreaChange then reports the smaller canvas and the engine
        // refits its draw rect, the same resize path the soft keyboard's
        // RESIZE avoid mode exercises; the deck keeps the natural
        // wide-short keyboard shape (a 1024x688 landscape tablet renders
        // ~66x41vp full-layout keys). Short landscape phones: side-by-side
        // — canvas left, deck right half, because halving a ~360vp-tall
        // window would starve both halves (~160vp deck rows, ~213x160
        // picture). keyboardVisible can only be true on touch devices
        // (2in1 mounts no toggle for it), so no IS_DESKTOP guard is
        // needed.
        if (!IS_DESKTOP && this.keyboardVisible && this.keyboardDocked) {
          Column() {
            this.dockedKeyboardPanel()
          }
          .width(this.dockedBottomSplit() ? '100%' : '50%')
          .height(this.dockedBottomSplit() ? '50%' : '100%')
        }
      }
      .width('100%')
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#101014')
    // Settings as a half-modal sheet, identical on every device. Default
    // sheet style depends on window width (<600vp bottom, 600-840 center,
    // >=840 spring-loaded) and 2in1 adds its own defaults (hover-mode
    // takeover, shadow on 2in1 only, plateless close icon), so everything
    // that differs is pinned here: forced centered floating card + shadow +
    // mask (center style masks by default), the same on the 2in1 as on
    // tablet. Designed width 520vp so the card reads as a dialog, clamped
    // to the window on narrower (portrait phone) windows, where CENTER
    // degrades to the bottom style — forced landscape is gone, see
    // EntryAbility.
    .bindSheet(this.showSettings, this.settingsSheet(), {
      preferType: SheetType.CENTER,
      width: this.settingsSheetWidthVp(),
      height: SheetSize.FIT_CONTENT,
      backgroundColor: '#1A1A20',
      showClose: false,
      enableHoverMode: false,
      shadow: ShadowStyle.OUTER_FLOATING_MD,
      onDisappear: () => {
        this.showSettings = false;
      }
    })
    .focusable(true)
    // Guest-owned keys are consumed here before the framework's focus
    // traversal or button activation can eat them; everything else falls
    // through to handleKey below. The predicates keep this handler and the
    // field's own exclusive: with the field active the field injects first, and
    // an open overlay keeps the keys for itself.
    .onKeyPreIme((event: KeyEvent): boolean => {
      if (this.handleChromeChord(event) || this.handleActionPanelKey(event)) {
        return true;
      }
      if (this.imeFieldActive() || this.modalOpen()) {
        return false;
      }
      return this.injectGuestOwnedKey(event, true);
    })
    // A modifier released while another window held focus never delivers its
    // key-up here; clearing the latch on blur keeps a later bare C from being
    // read as the chord.
    .onBlur(() => {
      this.hostCtrlDown = false;
      this.hostAltDown = false;
    })
    // An explicit defaultFocus(true) makes the initial page-focus descent land
    // on the first focusable child — the invisible IME TextArea on touch
    // devices — and the soft keyboard then rises at every launch. 2in1 has no
    // imeLayer and keeps it so hardware keys work without a prior click.
    .defaultFocus(IS_DESKTOP)
    .onKeyEvent((event: KeyEvent) => {
      this.handleKey(event);
    })
  }
}
