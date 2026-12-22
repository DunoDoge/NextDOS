import { KeyCode } from '@kit.InputKit';

/**
 * Filter deciding which HarmonyOS key events are forwarded to the emulator.
 * The native embed layer maps @ohos.multimodalInput.keyCode values to SDL
 * scancodes and synthesizes SDL keyboard events for the engine's mapper,
 * which handles Shift/Ctrl/Alt state on its own — callers deliver plain
 * per-key down/up events.
 */
export class DosKeyMap {
  static isInjectable(keyCode: number): boolean {
    const code: number = keyCode;
    // Letters A-Z (2017..2042) and digits 0-9 (2000..2009).
    if (code >= KeyCode.KEYCODE_0 && code <= KeyCode.KEYCODE_Z) {
      return true;
    }
    // F1-F12.
    if (code >= KeyCode.KEYCODE_F1 && code <= KeyCode.KEYCODE_F12) {
      return true;
    }
    // Numpad 0-9 (2103..2112) and keypad operators/separator (2113..2122).
    if (code >= KeyCode.KEYCODE_NUMPAD_0 && code <= KeyCode.KEYCODE_NUMPAD_RIGHT_PAREN) {
      return true;
    }
    switch (code) {
      // Navigation.
      case KeyCode.KEYCODE_DPAD_UP:
      case KeyCode.KEYCODE_DPAD_DOWN:
      case KeyCode.KEYCODE_DPAD_LEFT:
      case KeyCode.KEYCODE_DPAD_RIGHT:
      case KeyCode.KEYCODE_PAGE_UP:
      case KeyCode.KEYCODE_PAGE_DOWN:
      case KeyCode.KEYCODE_MOVE_HOME:
      case KeyCode.KEYCODE_MOVE_END:
      case KeyCode.KEYCODE_INSERT:
      // Editing.
      case KeyCode.KEYCODE_TAB:
      case KeyCode.KEYCODE_SPACE:
      case KeyCode.KEYCODE_ENTER:
      case KeyCode.KEYCODE_NUMPAD_ENTER:
      case KeyCode.KEYCODE_DEL:
      case KeyCode.KEYCODE_FORWARD_DEL:
      case KeyCode.KEYCODE_ESCAPE:
      // Modifiers.
      case KeyCode.KEYCODE_SHIFT_LEFT:
      case KeyCode.KEYCODE_SHIFT_RIGHT:
      case KeyCode.KEYCODE_CTRL_LEFT:
      case KeyCode.KEYCODE_CTRL_RIGHT:
      case KeyCode.KEYCODE_ALT_LEFT:
      case KeyCode.KEYCODE_ALT_RIGHT:
      case KeyCode.KEYCODE_CAPS_LOCK:
      case KeyCode.KEYCODE_SCROLL_LOCK:
      case KeyCode.KEYCODE_NUM_LOCK:
      case KeyCode.KEYCODE_BREAK:
      // Punctuation.
      case KeyCode.KEYCODE_GRAVE:
      case KeyCode.KEYCODE_MINUS:
      case KeyCode.KEYCODE_EQUALS:
      case KeyCode.KEYCODE_COMMA:
      case KeyCode.KEYCODE_PERIOD:
      case KeyCode.KEYCODE_LEFT_BRACKET:
      case KeyCode.KEYCODE_RIGHT_BRACKET:
      case KeyCode.KEYCODE_BACKSLASH:
      case KeyCode.KEYCODE_SEMICOLON:
      case KeyCode.KEYCODE_APOSTROPHE:
      case KeyCode.KEYCODE_SLASH:
      case KeyCode.KEYCODE_AT:
      case KeyCode.KEYCODE_PLUS:
      case KeyCode.KEYCODE_STAR:
      case KeyCode.KEYCODE_POUND:
        return true;
      default:
        return false;
    }
  }

  /**
   * Keys the ArkUI focus system drives traversal with; the guest owns them
   * (Tab completes the command line, the direction keys recall history and
   * steer games), so Index intercepts them at the onKeyPreIme stage before
   * traversal runs. Tab needs the interception to reach the guest at all; the
   * direction keys need it only to keep focus off the touch-only chrome.
   */
  static isTraversalKey(keyCode: number): boolean {
    switch (keyCode) {
      case KeyCode.KEYCODE_TAB:
      case KeyCode.KEYCODE_DPAD_UP:
      case KeyCode.KEYCODE_DPAD_DOWN:
      case KeyCode.KEYCODE_DPAD_LEFT:
      case KeyCode.KEYCODE_DPAD_RIGHT:
        return true;
      default:
        return false;
    }
  }

  /**
   * Guest-owned keys whose platform key-up is never delivered to the app:
   * measured on device, three Tab presses reached onKeyPreIme as make only,
   * while the direction keys and Enter delivered both halves. The injection
   * site must therefore emit the break itself (a lone make arms the guest
   * typematic with nothing to disarm it); Tab is not a hold key, so pairing
   * costs nothing.
   */
  static needsSynthesizedKeyUp(keyCode: number): boolean {
    return keyCode === KeyCode.KEYCODE_TAB;
  }

  /**
   * Keys that activate a focused UI control instead of reaching the
   * guest. Only the page root intercepts these: while the IME field is
   * focused, Enter must stay on the content-diff path (the field commits
   * a newline, the diff injects it) so the soft keyboard's Enter and the
   * hardware Enter behave identically.
   */
  static isActivationKey(keyCode: number): boolean {
    switch (keyCode) {
      case KeyCode.KEYCODE_ENTER:
      case KeyCode.KEYCODE_NUMPAD_ENTER:
        return true;
      default:
        return false;
    }
  }

  /**
   * Keys an edit box consumes when it holds focus (text insertion, Enter,
   * backspace, CapsLock). While the IME input field is active these reach the
   * guest through the field's content diff, never by direct injection, or every
   * keystroke would be delivered twice. TAB is the exception the edit box cannot
   * forward (it produces no content): it is injected in
   * Index.injectGuestOwnedKey, and it stays in this list so that the declined
   * interception (a modal is open) keeps Tab away from the guest instead of
   * letting it fall through to the direct-injection path.
   */
  static isImeHandled(keyCode: number): boolean {
    const code: number = keyCode;
    // Letters A-Z and digits 0-9.
    if (code >= KeyCode.KEYCODE_0 && code <= KeyCode.KEYCODE_Z) {
      return true;
    }
    // Numpad 0-9 and keypad operators/separator.
    if (code >= KeyCode.KEYCODE_NUMPAD_0 && code <= KeyCode.KEYCODE_NUMPAD_RIGHT_PAREN) {
      return true;
    }
    switch (code) {
      case KeyCode.KEYCODE_SPACE:
      case KeyCode.KEYCODE_ENTER:
      case KeyCode.KEYCODE_NUMPAD_ENTER:
      case KeyCode.KEYCODE_DEL:
      case KeyCode.KEYCODE_FORWARD_DEL:
      case KeyCode.KEYCODE_TAB:
      case KeyCode.KEYCODE_CAPS_LOCK:
      // Punctuation — typed text on the hardware layout.
      case KeyCode.KEYCODE_GRAVE:
      case KeyCode.KEYCODE_MINUS:
      case KeyCode.KEYCODE_EQUALS:
      case KeyCode.KEYCODE_COMMA:
      case KeyCode.KEYCODE_PERIOD:
      case KeyCode.KEYCODE_LEFT_BRACKET:
      case KeyCode.KEYCODE_RIGHT_BRACKET:
      case KeyCode.KEYCODE_BACKSLASH:
      case KeyCode.KEYCODE_SEMICOLON:
      case KeyCode.KEYCODE_APOSTROPHE:
      case KeyCode.KEYCODE_SLASH:
        return true;
      default:
        return false;
    }
  }
}
