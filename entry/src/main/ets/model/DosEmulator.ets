import testNapi from 'libentry.so';
import type { FrameInfo, MouseLayout } from 'libentry.so';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { KeyCode } from '@kit.InputKit';
import { AppSettings, NetworkParams } from './AppSettings';
import { CdImage, CdStaged } from './CdImage';
import { MountFolder } from './MountFolder';

const TAG: string = 'NextDOS';
const FRAME_INTERVAL_MS: number = 16;

/**
 * High-level DOS emulator controller on top of the DOSBox Staging embed
 * layer. Generates the dosbox config file ([autoexec] mounts the C: drive),
 * spawns the native emulator thread, drives the frame loop, and forwards
 * key/mouse events.
 */
export class DosEmulator {
  onFrame: (frame: FrameInfo) => void = (frame: FrameInfo): void => {
  };

  private confPath: string = '';
  private mountedFolder: string = '';
  // Sandbox slot path staged by CdImage ('' = no CD); drives the D: line
  // in [autoexec] and the running-guest mount/unmount injections.
  private cdImagePath: string = '';
  private timerId: number = -1;
  private lastSeq: number = 0;
  private running: boolean = false;
  private paused: boolean = false;
  private tickCount: number = 0;
  // Serialization tail for typeIntoGuest: paced down/up pairs from
  // interleaved calls (IME commits arrive per content change) would
  // corrupt the guest's modifier state, so bursts are queued instead.
  private typeChain: Promise<void> = Promise.resolve();

  /** First-run: copy the boot floppy image into the sandbox and write the config.
   * The DOSBox resource tree is deployed natively from rawfile (see
   * ohos_resources.cpp). Settings must load before the config generator
   * reads them; auto-mount restores the last session's folder through the
   * [autoexec] mount and boots unmounted when the folder went away. The
   * persisted CD entry is restored only when the slot image still looks
   * loadable; otherwise the record is cleared, the slot wiped and a user
   * facing warning returned for the caller to toast. Returns the warning
   * ('' = nothing to report). */
  async bootstrap(ctx: common.UIAbilityContext): Promise<string> {
    await AppSettings.load(ctx);
    await this.copyRawFile(ctx, 'fd.img');
    this.confPath = ctx.filesDir + '/dosbox.conf';
    if (AppSettings.autoMount && AppSettings.lastMountDir !== '') {
      try {
        // Picker grants persist but stay inactive across restarts: activate
        // the recorded URI before probing the path. Legacy download-folder
        // mounts record no URI and keep their original persistent grant,
        // so they just skip this.
        await MountFolder.activateAccess(AppSettings.lastMountUri);
        MountFolder.verifyAccess(AppSettings.lastMountDir);
        this.mountedFolder = AppSettings.lastMountDir;
      } catch (error) {
        const err = error as BusinessError;
        hilog.warn(0x0000, TAG, 'auto-mount skipped, folder gone: %{public}s', err.message);
      }
    }
    let bootWarning: string = '';
    if (AppSettings.lastCdImage !== '') {
      try {
        CdImage.verifySlotMountable(AppSettings.lastCdImage);
        this.cdImagePath = AppSettings.lastCdImage;
      } catch (error) {
        const err = error as BusinessError;
        AppSettings.setLastCdImage('');
        try {
          CdImage.clearSlot(ctx);
        } catch (cleanError) {
          // Best-effort wipe: a missing slot dir (record points at cleared
          // data) lands here too, so it is not an error.
          const cleanErr = cleanError as BusinessError;
          hilog.warn(0x0000, TAG, 'cd slot cleanup failed: %{public}s', cleanErr.message);
        }
        bootWarning = '上次挂载的光盘镜像不可用，已清除挂载记录';
        hilog.warn(0x0000, TAG, 'cd slot unmountable, persisted entry cleared: %{public}s', err.message);
      }
    }
    this.writeConfig();
    testNapi.initResources(ctx.resourceManager);
    testNapi.init(this.confPath);
    hilog.info(0x0000, TAG, 'emulator initialized: %{public}s', this.confPath);
    return bootWarning;
  }

  private async copyRawFile(ctx: common.UIAbilityContext, name: string): Promise<void> {
    const dest: string = ctx.filesDir + '/' + name;
    const data: Uint8Array = await ctx.resourceManager.getRawFileContent(name);
    const file = fs.openSync(dest, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    fs.writeSync(file.fd, data.buffer);
    fs.closeSync(file);
    hilog.info(0x0000, TAG, 'copied rawfile %{public}s to sandbox', name);
  }

  /** Regenerates the dosbox config; the C: mount lives in [autoexec].
   * CPU speed uses the modern cpu_cycles settings (the legacy `cycles` is
   * deprecated in dosbox-staging): 'max' caps both real/protected mode,
   * a fixed value plus protected=auto applies one speed to both. [mixer]
   * nosound is boot-time only, so mute and cycles take effect on restart.
   * [ethernet]/[ipx] are the network settings: the NE2000 card runs on the
   * slirp user-mode NAT backend (statically linked, see cpp/CMakeLists.txt),
   * port forwards are passed through verbatim, and the virtual network
   * parameters always come from resolvedNetworkParams() so the generated
   * config matches the network slirp actually starts on. */
  private writeConfig(): void {
    const net: NetworkParams = AppSettings.resolvedNetworkParams();
    let conf = '[sdl]\n';
    conf += 'presentation_mode = dos-rate\n';
    conf += 'vsync = off\n';
    conf += 'fullscreen = off\n';
    conf += '\n';
    conf += '[cpu]\n';
    conf += 'cpu_cycles = ' + AppSettings.cpuCycles + '\n';
    conf += 'cpu_cycles_protected = ' + (AppSettings.cpuCycles === 'max' ? 'max' : 'auto') + '\n';
    conf += '\n';
    conf += '[mixer]\n';
    conf += 'nosound = ' + (AppSettings.mute ? 'on' : 'off') + '\n';
    // final_output queue = blocksize + prebuffer frames must cover the
    // largest per-callback request OHAudio may issue (up to 100 ms in
    // NORMAL latency mode) or every callback short-fills and playback
    // throughput collapses; 100 is also the engine's MaxPrebufferMs clamp.
    conf += 'prebuffer = 100\n';
    conf += '\n';
    // Seamless pointer: the engine's upstream docs recommend this mode for
    // touch screens — the INT 33h DOS driver positions the guest cursor from
    // absolute touch/mouse coordinates while PS/2 consumers keep the injected
    // relative deltas. middle_release stays off: with it on, the first
    // physical middle-press is swallowed to toggle capture, which silently
    // flips the DOS driver from absolute back to relative mode (no touch
    // device has a middle button to flip it back). Boot-time only.
    conf += '[mouse]\n';
    conf += 'mouse_capture = seamless\n';
    conf += 'mouse_middle_release = false\n';
    conf += '\n';
    conf += '[ethernet]\n';
    conf += 'ne2000 = ' + (AppSettings.netNe2000 ? 'on' : 'off') + '\n';
    conf += 'tcp_port_forwards = ' + AppSettings.sanitizeLine(AppSettings.netTcpForwards) + '\n';
    conf += 'udp_port_forwards = ' + AppSettings.sanitizeLine(AppSettings.netUdpForwards) + '\n';
    conf += 'slirp_netmask = ' + net.netmask + '\n';
    conf += 'slirp_host = ' + net.gateway + '\n';
    conf += 'slirp_dns = ' + net.dns + '\n';
    conf += 'slirp_dhcp_start = ' + net.ip + '\n';
    conf += '\n';
    conf += '[ipx]\n';
    conf += 'ipx = ' + (AppSettings.netIpx ? 'on' : 'off') + '\n';
    conf += '\n';
    conf += '[autoexec]\n';
    if (this.mountedFolder !== '') {
      conf += 'mount c ' + this.mountedFolder + '\n';
      conf += 'c:\n';
    }
    if (this.cdImagePath !== '') {
      // The unified MOUNT program, not the imgmount alias: imgmount prints a
      // deprecation warning on every boot. The explicit -t iso keeps .img
      // files from being geometry-sniffed as floppy/hdd images.
      conf += 'mount d ' + this.cdImagePath + ' -t iso\n';
    }
    conf += '\n';
    const file = fs.openSync(this.confPath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    fs.writeSync(file.fd, conf);
    fs.closeSync(file);
  }

  /** Regenerates the config from the current AppSettings so the next
   * start()/reset() boots with them (boot-time settings: restart applies). */
  rewriteConfig(): void {
    if (this.confPath === '') {
      return;
    }
    this.writeConfig();
  }

  /** Spawns the emulator thread. Must not be called while already running. */
  start(): void {
    if (this.running) {
      return;
    }
    testNapi.start(this.confPath);
    this.running = true;
    this.paused = false;
  }

  /**
   * Mounts a host folder as the emulated C: drive. Records the folder (path
   * + picker URI) as the auto-mount target and into the recent-mount MRU,
   * regenerates the config so later boots re-mount it, and applies the mount
   * to a RUNNING guest by typing the DOS `mount` and `c:` commands — no
   * engine restart. A path that is not printable ASCII takes the restart
   * road instead: the injection cannot type it, and the engine's UTF-8
   * autoexec passthrough patch (see NOTICE.md) is what lets the [autoexec]
   * mount line carry it verbatim.
   *
   * Returns true when the engine was restarted to apply the mount.
   */
  async mountFolder(dir: string, uri: string): Promise<boolean> {
    const wasRunning: boolean = this.running;
    this.mountedFolder = dir;
    AppSettings.setLastMountDir(dir);
    AppSettings.setLastMountUri(uri);
    AppSettings.recordMount(dir, uri);
    this.writeConfig();
    testNapi.mountFolder(dir);
    if (!wasRunning) {
      this.start();
      return false;
    }
    if (!MountFolder.isTypeable(dir)) {
      this.reset();
      return true;
    }
    await this.typeIntoGuest('mount c ' + dir + '\r');
    // Delay so the guest finishes the mount before the `c:` keystrokes arrive.
    await DosEmulator.sleepMs(300);
    await this.typeIntoGuest('c:\r');
    return false;
  }

  /** Unmounts C: by typing `mount -u c` into the running guest. Only ends
   * this session's mount — lastMountDir is kept so auto-mount can restore
   * the folder on the next boot (the auto-mount toggle governs that). */
  async unmountFolder(): Promise<void> {
    const wasRunning: boolean = this.running;
    this.mountedFolder = '';
    this.writeConfig();
    testNapi.unmountFolder();
    if (!wasRunning) {
      return;
    }
    await this.typeIntoGuest('mount -u c\r');
  }

  isFolderMounted(): boolean {
    return this.mountedFolder !== '';
  }

  /**
   * Mounts the staged CD image (CdImage slot) as the guest D: drive. On a
   * not-yet-running engine the [autoexec] line does the mount at boot;
   * while running, the `mount d ... -t iso` line is typed into the guest.
   * No dedicated NAPI export: the mount is config + injection, like the
   * C: folder mount. Failures roll the persisted state back, so the
   * caller's slot cleanup never leaves lastCdImage pointing at deleted
   * files.
   */
  async mountCd(staged: CdStaged): Promise<void> {
    const wasRunning: boolean = this.running;
    this.cdImagePath = staged.path;
    AppSettings.setLastCdImage(staged.path);
    try {
      this.writeConfig();
      if (!wasRunning) {
        this.start();
        return;
      }
      await this.typeIntoGuest('mount d ' + staged.path + ' -t iso\r');
    } catch (error) {
      // The caller wipes the slot files on failure; roll the persisted
      // state back first or lastCdImage would point at deleted files. A
      // config write that failed midway also leaves a truncated file, so
      // regenerate it without the D: line while at it.
      const err = error as BusinessError;
      this.cdImagePath = '';
      AppSettings.setLastCdImage('');
      this.writeConfig();
      // arkts-limited-throw: rethrowing the BusinessError cast directly is
      // rejected; the caller only reads .message, so wrap it in a fresh Error.
      throw new Error(err.message);
    }
  }

  /** Unmounts D: by typing `mount -u d` into the running guest and clears
   * the persisted slot entry — the caller deletes the slot files only
   * after this resolves, so the files never vanish before the unmount
   * keystrokes are injected. */
  async unmountCd(): Promise<void> {
    const wasRunning: boolean = this.running;
    this.cdImagePath = '';
    AppSettings.setLastCdImage('');
    this.writeConfig();
    if (!wasRunning) {
      return;
    }
    await this.typeIntoGuest('mount -u d\r');
  }

  isCdMounted(): boolean {
    return this.cdImagePath !== '';
  }

  isRunning(): boolean {
    return this.running;
  }

  stop(): void {
    if (!this.running) {
      return;
    }
    testNapi.stop();
    this.running = false;
    this.paused = false;
  }

  /** Full re-initialization of all DOSBox modules with the same config. */
  reset(): void {
    testNapi.reset();
    this.running = true;
    this.paused = false;
  }

  pause(): void {
    testNapi.pause();
    this.paused = true;
  }

  resume(): void {
    testNapi.resume();
    this.paused = false;
  }

  togglePause(): void {
    if (this.paused) {
      this.resume();
    } else {
      this.pause();
    }
  }

  /** Injects a HarmonyOS key event; unknown codes are dropped natively. The
   * optional shift hint only fixes the synthesized SDL keysym (see
   * input_inject_key); modifier semantics come from real Shift/Ctrl/Alt
   * down/up events the caller wraps the key in. */
  injectKey(keyCode: number, down: boolean, shift: boolean = false): void {
    // Before the running gate: the log must capture what the platform
    // delivered even while the engine is down — it is the on-device
    // instrument that tells a lost key-up from an auto-repeat flood.
    hilog.debug(0x0000, TAG, 'injectKey code=%{public}d down=%{public}d',
      keyCode, down ? 1 : 0);
    if (this.running) {
      testNapi.injectKey(keyCode, down, shift);
    }
  }

  /** Releases every key whose down was injected and never released: a
   * key-up lost in the platform's dispatch leaves the guest typematic
   * re-pressing the key forever, and this is the recovery path. */
  releaseAllKeys(): void {
    if (this.running) {
      testNapi.releaseAllKeys();
    }
  }

  /** action: 0=move, 1=button, 2=wheel (see Index.d.ts). */
  injectMouse(action: number, button: number, x: number, y: number,
    relX: number, relY: number): void {
    if (this.running) {
      testNapi.injectMouse(action, button, x, y, relX, relY);
    }
  }

  /** Reports the ArkTS canvas size (vp) so the engine computes its draw
   * rect (aspect-corrected fit) in the same coordinate space. */
  setCanvasSize(width: number, height: number): void {
    testNapi.setCanvasSize(width, height);
  }

  /** Engine-side mouse layout snapshot: draw rect (canvas space) plus
   * render size; valid=false before the first viewport update. */
  getMouseLayout(): MouseLayout {
    return testNapi.getMouseLayout();
  }

  startFrameLoop(): void {
    if (this.timerId !== -1) {
      return;
    }
    this.timerId = setInterval(() => {
      this.tick();
    }, FRAME_INTERVAL_MS);
  }

  stopFrameLoop(): void {
    if (this.timerId !== -1) {
      clearInterval(this.timerId);
      this.timerId = -1;
    }
  }

  private tick(): void {
    if (!this.running) {
      return;
    }
    // Cheap poll first: getFrame() copies the whole BGRA frame on this
    // (UI) thread, so a static guest screen must not pay that every 16 ms
    // — the constant main-thread work inflates click/touch response latency.
    if (testNapi.getFrameSeq() === this.lastSeq) {
      return;
    }
    // No re-check needed: the snapshot seq only grows, so any frame fetched
    // after a changed poll is newer than the last forwarded one. The
    // returned buffer is one reused native-owned ArrayBuffer: onFrame must
    // consume it synchronously (EmulatorScreen writes it into its PixelMap
    // before returning) and never retain it — the next getFrame() call
    // overwrites the same bytes.
    const frame: FrameInfo = testNapi.getFrame();
    this.lastSeq = frame.seq;
    this.onFrame(frame);
    this.tickCount++;
    if (this.tickCount % 600 === 0) {
      hilog.info(0x0000, TAG, 'tick seq=%{public}d w=%{public}d h=%{public}d mode=%{public}d bytes=%{public}d',
        frame.seq, frame.width, frame.height, frame.mode, frame.buffer.byteLength);
    }
  }

  isPaused(): boolean {
    return this.paused;
  }

  /** ASCII character → HarmonyOS keyCode, or -1 when not typable. */
  private static charToKeyCode(ch: string): number {
    const code: number = ch.charCodeAt(0);
    if (ch >= 'a' && ch <= 'z') {
      return KeyCode.KEYCODE_A + (code - 97);
    }
    if (ch >= 'A' && ch <= 'Z') {
      return KeyCode.KEYCODE_A + (code - 65);
    }
    if (ch >= '0' && ch <= '9') {
      return KeyCode.KEYCODE_0 + (code - 48);
    }
    switch (ch) {
      case '\t':
        return KeyCode.KEYCODE_TAB;
      case ' ':
        return KeyCode.KEYCODE_SPACE;
      case '\r':
      case '\n':
        return KeyCode.KEYCODE_ENTER;
      // US-layout punctuation row by row.
      case '`':
        return KeyCode.KEYCODE_GRAVE;
      case '-':
        return KeyCode.KEYCODE_MINUS;
      case '=':
        return KeyCode.KEYCODE_EQUALS;
      case '[':
        return KeyCode.KEYCODE_LEFT_BRACKET;
      case ']':
        return KeyCode.KEYCODE_RIGHT_BRACKET;
      case '\\':
        return KeyCode.KEYCODE_BACKSLASH;
      case ';':
      case ':':
        return KeyCode.KEYCODE_SEMICOLON;
      case '\'':
        return KeyCode.KEYCODE_APOSTROPHE;
      case ',':
        return KeyCode.KEYCODE_COMMA;
      case '.':
        return KeyCode.KEYCODE_PERIOD;
      case '/':
        return KeyCode.KEYCODE_SLASH;
      default:
        break;
    }
    return -1;
  }

  /**
   * Whether the character sits on the shifted plane of the US layout
   * (uppercase letters and shifted punctuation); used to wrap the key
   * press in Shift down/up events.
   */
  private static needsShift(ch: string): boolean {
    if (ch >= 'A' && ch <= 'Z') {
      return true;
    }
    switch (ch) {
      case '!':
      case '@':
      case '#':
      case '$':
      case '%':
      case '^':
      case '&':
      case '*':
      case '(':
      case ')':
      case '_':
      case '+':
      case '{':
      case '}':
      case '|':
      case ':':
      case '"':
      case '<':
      case '>':
      case '?':
      case '~':
        return true;
      default:
        return false;
    }
  }

  private static sleepMs(ms: number): Promise<void> {
    return new Promise<void>((resolve: (v: void) => void) => {
      setTimeout(() => {
        resolve();
      }, ms);
    });
  }

  /**
   * Types text into the running guest through the keyboard-injection
   * path (down/up pairs, spaced so the BIOS key buffer keeps up). Bursts
   * are serialized on one queue so concurrent callers (IME content changes)
   * cannot interleave paced modifier/keystroke pairs.
   */
  typeIntoGuest(text: string): Promise<void> {
    if (!this.running) {
      return Promise.resolve();
    }
    this.typeChain = this.typeChain.then(() => {
      return this.typeChars(text);
    });
    return this.typeChain;
  }

  /**
   * Queues count backspace pairs on the same serialized chain as
   * typeIntoGuest: IME-diff deletions must keep their order relative to
   * paced inserts (a synchronous inject here would overtake characters
   * still waiting in the queue and delete the wrong ones).
   */
  backspaceIntoGuest(count: number): Promise<void> {
    if (!this.running || count <= 0) {
      return Promise.resolve();
    }
    this.typeChain = this.typeChain.then(() => {
      return this.tapBackspaces(count);
    });
    return this.typeChain;
  }

  private async tapBackspaces(count: number): Promise<void> {
    for (let i = 0; i < count; i++) {
      testNapi.injectKey(KeyCode.KEYCODE_DEL, true, false);
      testNapi.injectKey(KeyCode.KEYCODE_DEL, false, false);
      await DosEmulator.sleepMs(20);
    }
  }

  private async typeChars(text: string): Promise<void> {
    for (let i = 0; i < text.length; i++) {
      const ch: string = text.charAt(i);
      const keyCode: number = DosEmulator.charToKeyCode(ch);
      if (keyCode < 0) {
        continue;
      }
      const withShift: boolean = DosEmulator.needsShift(ch);
      if (withShift) {
        testNapi.injectKey(KeyCode.KEYCODE_SHIFT_LEFT, true, true);
        await DosEmulator.sleepMs(30);
      }
      testNapi.injectKey(keyCode, true, withShift);
      testNapi.injectKey(keyCode, false, withShift);
      if (withShift) {
        await DosEmulator.sleepMs(30);
        testNapi.injectKey(KeyCode.KEYCODE_SHIFT_LEFT, false, true);
      }
      await DosEmulator.sleepMs(20);
    }
  }
}
