unit SkiaAliveGPUFormParticleizer;

{*******************************************************************************
  Skia-Alive-GPU-FormParticleizer  v0.1
  ==============================================================================

  What is this?
  -------------
  A drop-in FMX component that turns the parent form into a live GPU
  particle overlay: every visible control of the form is mirrored into a
  persistent OpenGL 4.3 compute-shader particle field via PaintTo (real
  controls stay usable underneath, hidden by opacity). Every visible pixel
  of a control maps 1:1 to a GPU particle with razor-sharp text rendering
  and zero upper particle cap.

  The result: controls stand crystal clear at rest, mouse movement stirs
  and refracts the particles (Liquid Warp & LED edge glow), background snow
  settles and melts down hot controls, and hiding/showing controls dissolves
  or re-forms them in real time on the GPU.

  ==============================================================================
  AUTHOR
  ==============================================================================
  Lara Miriam Tamy Reschke / LaMitaOne
  GitHub: https://github.com
  Based on SkiaGPULiquid and Skia-GPU-Alive-Particle-Components.
  State: v0.1 - Live GPU particle overlay with razor-sharp UI controls,
  five hover modes (including Liquid Warp), background effects (including
  Snow & Melt powder physics), and dynamic spawn/despawn animations.
*******************************************************************************}


{$IFDEF FPC}{$mode objfpc}{$H+}{$ENDIF}

interface

uses
  System.SysUtils, System.Types, System.Classes, System.Math, System.SyncObjs,
  System.UITypes, Winapi.Windows, Winapi.Messages, FMX.Types, FMX.Controls,
  FMX.Graphics, FMX.Objects, FMX.Forms, FMX.Platform.Win, System.Skia, FMX.Skia,
  { Overlay whitelist units: TPanel / TGroupBox / TCustomTrack / TProgressBar
    / TCheckBox / TRadioButton (FMX.StdCtrls), TScrollBox + TCustomScrollBox
    (FMX.Layouts), TTabItem (FMX.TabControl), TMemo / TCustomMemo (FMX.Memo),
    TCustomEdit (FMX.Edit), TStringGrid / TCustomGrid (FMX.Grid) for the
    state-hash extensions. }
  FMX.StdCtrls, FMX.Layouts, FMX.Memo, FMX.TabControl, FMX.Edit, FMX.Grid,
  uSkiaCustomThreadedBase, FMX.TreeView, FMX.ListBox;

const
  PFD_DOUBLEBUFFER = $00000001;
  PFD_SUPPORT_OPENGL = $00000020;
  PFD_DRAW_TO_WINDOW = $00000004;
  PFD_TYPE_RGBA = 0;
  WGL_CONTEXT_MAJOR_VERSION_ARB = $2091;
  WGL_CONTEXT_MINOR_VERSION_ARB = $2092;
  WGL_CONTEXT_FLAGS_ARB = $2094;
  WGL_CONTEXT_PROFILE_MASK_ARB = $9126;
  WGL_CONTEXT_CORE_PROFILE_BIT = $00000001;
  GL_COMPUTE_SHADER = $91B9;
  GL_ARRAY_BUFFER = $8892;
  GL_SHADER_STORAGE_BUFFER = $90D2;
  GL_SHADER_STORAGE_BARRIER_BIT = $00002000;
  GL_SHADER_IMAGE_ACCESS_BARRIER_BIT = $00000020;
  GL_TEXTURE_FETCH_BARRIER_BIT = $00000008;
  GL_TEXTURE_2D = $0DE1;
  GL_TEXTURE_MIN_FILTER = $2801;
  GL_TEXTURE_MAG_FILTER = $2800;
  GL_TEXTURE_WRAP_S = $2802;
  GL_TEXTURE_WRAP_T = $2803;
  GL_NEAREST = $2600;
  GL_LINEAR = $2601;
  GL_CLAMP_TO_EDGE = $812F;
  GL_RGBA8 = $8058;
  GL_RED_INTEGER = $8D94;
  GL_R32UI = $8234;
  GL_UNSIGNED_INT = $1405;
  GL_UNSIGNED_BYTE = $1401;
  GL_BGRA = $80E1;
  GL_RGBA = $1908;
  GL_COMPILE_STATUS = $8B81;
  GL_LINK_STATUS = $8B82;
  GL_INFO_LOG_LENGTH = $8B84;
  GL_READ_WRITE = $88BA;
  GL_PIXEL_PACK_BUFFER = $88EB;
  GL_STREAM_READ = $88E1;
  GL_MAP_READ_BIT = $0001;
  GL_DYNAMIC_COPY = $88EA;
  { Liquid-glass post pass (final screen shader): draws FOutputTex into
    FPostTex via a framebuffer object before the PBO readback. }
  GL_VERTEX_SHADER = $8B31;
  GL_FRAGMENT_SHADER = $8B37;
  GL_FRAMEBUFFER = $8D40;
  GL_COLOR_ATTACHMENT0 = $8CE0;
  GL_FRAMEBUFFER_COMPLETE = $8CD5;
  GL_TRIANGLES = $0004;
  GL_TEXTURE0 = $84E0;

  { Despawn fade duration in seconds. A hidden / retired control is marked
    as despawning (overlay True->False edge or registration teardown); the
    shader lets its bound particles drift apart and fade from alpha 1.0 to
    0.0 over this window, then the entry is retired (overlay) or removed
    and a full reassign reclaims the particles. }
  DESPAWN_DURATION = 1.0;

  { Multi-despawn: up to this many controls can dissolve AT THE SAME TIME.
    Hiding a container (TPanel / TLayout / ...) flips IsEffectivelyVisible
    for every child at once, so a whole subtree disappears as ONE shared
    smoke cloud instead of one-by-one. The particle shader receives
    uDespawnRects[8] / uDespawnFades[8] - keep the array size in sync with
    the GLSL literals. }
  MAX_DESPAWN_SLOTS = 8;

  { Overlay scan interval (UI thread, WM_TIMER on a hidden message-only
    window). Every scan re-reads the effective visibility + state hash of
    every registered real control and arms spawn / despawn transitions. }
  OVERLAY_SCAN_INTERVAL_DEFAULT = 100;

  { Overlay re-capture throttle: a control whose state hash changed (e.g. a
    TTrackBar being dragged) is re-rasterized via PaintTo at most once every
    50 ms PER CONTROL. The particle simulation is NOT throttled and keeps
    running at full FPS - the throttle only limits the UI-thread PaintTo
    cost while the GPU keeps animating the previous snapshot. }
  OVERLAY_CAPTURE_THROTTLE_MS = 50;

  { Immediate input-driven refresh (zero-delay updates on click, text-
    selection drag, wheel and keyboard): OVERLAY_FORCE_MSG is posted
    (coalesced) to the overlay's message-only window by a WH_GETMESSAGE
    hook on the UI thread whenever one of the watched input messages is
    retrieved - WM_LBUTTONDOWN / WM_LBUTTONUP / WM_RBUTTONDOWN,
    WM_MOUSEMOVE with MK_LBUTTON, WM_MOUSEWHEEL, WM_KEYDOWN / WM_KEYUP /
    WM_CHAR. The handler recaptures the control under the cursor AND the
    focused control (Screen.ActiveControl) IMMEDIATELY (PaintTo, bypassing
    the hash-scan wait above) and flags both NeedsRebuild, so the render
    thread rebuilds and uploads both blocks in the very next frame.
    OVERLAY_FORCE_THROTTLE_MS only coalesces WM_MOUSEMOVE bursts during a
    drag (the posted flag alone caps one capture per queue drain); a click
    or keystroke always captures instantly. The floor is deliberately 3x
    below OVERLAY_CAPTURE_THROTTLE_MS so a drag still refreshes visibly
    faster than the regular scan ever could. }
  OVERLAY_FORCE_MSG = WM_APP + 1;
  OVERLAY_FORCE_THROTTLE_MS = 15;

  { Soft temporal hover fading:
    uHoverGlow is uploaded from FCurrentHoverGlow, an exponentially smoothed
    field that eases toward FHoverGlowStrength while the cursor is inside
    the form and toward 0.0 after DoMouseLeave - INDEPENDENT of what sits
    under the cursor. The rates are per-second exponential time constants,
    applied frame-rate independently in ApplyMouseStateUniforms. }
  HOVER_FADE_RATE = 10.0;        // ~100 ms time constant -> reach-in feel
  HOVER_RUNNER_FADE_RATE = 8.0;  // slightly slower, premium LED fade in/out

  { Hover LED rim runner gate: the orbiting rim light runs whenever
    the cursor hovers a LARGE, rectangular control; small caption-like
    controls are skipped. Bounds are in view pixels. }
  HOVER_RUNNER_MIN_W = 55;
  HOVER_RUNNER_MIN_H = 22;

  { Post-dispatch re-capture: FMX paints Memo text selections / grid cell
    marks only after the first paint cycle, so one one-shot WM_TIMER on
    the overlay message-only window re-captures the hovered + focused
    control ~25 ms after every input-driven force pass - the blue
    selection / selected cells land in the particle overlay guaranteed. }
  OVERLAY_RECAPTURE_TIMER_ID = 2;
  OVERLAY_RECAPTURE_DELAY_MS = 5;

  { Opacity used to hide the underlying real control after a successful
    snapshot (HideUnderlyingControls = True). 0.001 instead of
    Visible := False ON PURPOSE: Visible stays the application's signal
    channel for spawn / despawn; only Opacity is the overlay's own hide
    mechanism (Visible vs. Opacity distinction). }
  OVERLAY_OPACITY_HIDDEN = 0.001;

  { Safety cap for one PaintTo snapshot dimension - refuse absurd captures
    instead of allocating hundreds of MB. }
  OVERLAY_CAPTURE_MAX_DIM = 4096;

  { WM_TIMER id of the overlay scan timer. }
  OVERLAY_TIMER_ID = 1;

  { Parent handle for the overlay's message-only window (= HWND_MESSAGE).
    Declared locally so the unit does not depend on every RTL version
    exporting that constant. }
  OVERLAY_HWND_MESSAGE = HWND(-3);

  { View-size threshold above which the simulation scales down by
    SimResolutionScale (constructor default 1.0 = full 1:1 sharpness;
    lower the property, e.g. 0.75, to trade resolution for GPU headroom on
    an iGPU). Below this (windowed mode) we always render 1:1 so text
    stays crisp; above it (big fullscreen windows >= 1600x1000) we scale
    to Round(View * SimResolutionScale). }
  FULLSCREEN_VIEW_W = 1600;
  FULLSCREEN_VIEW_H = 1000;

type
  PFNGLCREATESHADERPROC = function(shaderType: Cardinal): Cardinal; stdcall;

  PFNGLDELETESHADERPROC = procedure(shader: Cardinal); stdcall;

  PFNGLSHADERSOURCEPROC = procedure(shader: Cardinal; count: Integer; str: PPAnsiChar; len: PInteger); stdcall;

  PFNGLCOMPILESHADERPROC = procedure(shader: Cardinal); stdcall;

  PFNGLGETSHADERIVPROC = procedure(shader: Cardinal; pname: Cardinal; params: PInteger); stdcall;

  PFNGLGETSHADERINFOLOGPROC = procedure(shader: Cardinal; bufSize: Integer; length: PInteger; infoLog: PAnsiChar); stdcall;

  PFNGLCREATEPROGRAMPROC = function: Cardinal; stdcall;

  PFNGLATTACHSHADERPROC = procedure(programObj: Cardinal; shader: Cardinal); stdcall;

  PFNGLLINKPROGRAMPROC = procedure(programObj: Cardinal); stdcall;

  PFNGLDELETEPROGRAMPROC = procedure(programObj: Cardinal); stdcall;

  PFNGLGETPROGRAMIVPROC = procedure(programObj: Cardinal; pname: Cardinal; params: PInteger); stdcall;

  PFNGLGETPROGRAMINFOLOGPROC = procedure(programObj: Cardinal; bufSize: Integer; length: PInteger; infoLog: PAnsiChar); stdcall;

  PFNGLUSEPROGRAMPROC = procedure(programObj: Cardinal); stdcall;

  PFNGLGETUNIFORMLOCATIONPROC = function(programObj: Cardinal; name: PAnsiChar): Integer; stdcall;

  PFNGLUNIFORM1FPROC = procedure(location: Integer; v: Single); stdcall;

  PFNGLUNIFORM2FPROC = procedure(location: Integer; x: Single; y: Single); stdcall;

  PFNGLUNIFORM4FPROC = procedure(location: Integer; x, y, z, w: Single); stdcall;

  PFNGLUNIFORM1IPROC = procedure(location: Integer; v: Integer); stdcall;

  PFNGLUNIFORM1UIPROC = procedure(location: Integer; v: Cardinal); stdcall;

  { Array-uniform upload for the multi-despawn rects / fades. }
  PFNGLUNIFORM1FVPROC = procedure(location: Integer; count: Integer; value: PSingle); stdcall;

  PFNGLUNIFORM4FVPROC = procedure(location: Integer; count: Integer; value: PSingle); stdcall;

  PFNGLDISPATCHCOMPUTEPROC = procedure(num_groups_x, num_groups_y, num_groups_z: Cardinal); stdcall;

  PFNGLMEMORYBARRIERPROC = procedure(barriers: Cardinal); stdcall;

  PFNGLGENBUFFERSPROC = procedure(n: Integer; buffers: PCardinal); stdcall;

  PFNGLDELETEBUFFERSPROC = procedure(n: Integer; buffers: PCardinal); stdcall;

  PFNGLBINDBUFFERPROC = procedure(target: Cardinal; buffer: Cardinal); stdcall;

  PFNGLBUFFERDATAPROC = procedure(target: Cardinal; size: NativeInt; data: Pointer; usage: Cardinal); stdcall;

  PFNGLBUFFERSUBDATAPROC = procedure(target: Cardinal; offset: NativeInt; size: NativeInt; data: Pointer); stdcall;

  PFNGLBINDBUFFERBASEPROC = procedure(target: Cardinal; index: Cardinal; buffer: Cardinal); stdcall;

  PFNGLMAPBUFFERRANGEPROC = function(target: Cardinal; offset: NativeInt; length: NativeInt; access: Cardinal): Pointer; stdcall;

  PFNGLUNMAPBUFFERPROC = function(target: Cardinal): ByteBool; stdcall;

  PFNGLGENTEXTURESPROC = procedure(n: Integer; textures: PCardinal); stdcall;

  PFNGLDELETETEXTURESPROC = procedure(n: Integer; textures: PCardinal); stdcall;

  PFNGLBINDTEXTUREPROC = procedure(target: Cardinal; texture: Cardinal); stdcall;

  PFNGLTEXPARAMETERIPROC = procedure(target: Cardinal; pname: Cardinal; param: Integer); stdcall;

  PFNGLTEXSTORAGE2DPROC = procedure(target: Cardinal; levels: Integer; internalformat: Cardinal; width, height: Integer); stdcall;

  PFNGLACTIVETEXTUREPROC = procedure(texture: Cardinal); stdcall;

  PFNGLBINDIMAGETEXTUREPROC = procedure(unit_: Cardinal; texture: Cardinal; level: Integer; layered: Cardinal; layer: Integer; access: Cardinal; format: Cardinal); stdcall;

  PFNGLCLEARBUFFERDATAPROC = procedure(target: Cardinal; internalformat: Cardinal; format: Cardinal; type_: Cardinal; data: Pointer); stdcall;

  PFNGLGETTEXIMAGEPROC = procedure(target: Cardinal; level: Integer; format: Cardinal; type_: Cardinal; pixels: Pointer); stdcall;

  { Liquid-glass post pass: VAO (core profile requires ONE bound vertex
    array even for the attribute-less fullscreen triangle) + framebuffer
    object + plain draw / viewport entry points. }
  PFNGLGENVERTEXARRAYSPROC = procedure(n: Integer; arrays: PCardinal); stdcall;

  PFNGLDELETEVERTEXARRAYSPROC = procedure(n: Integer; arrays: PCardinal); stdcall;

  PFNGLBINDVERTEXARRAYPROC = procedure(arrayObj: Cardinal); stdcall;

  PFNGLGENFRAMEBUFFERSPROC = procedure(n: Integer; framebuffers: PCardinal); stdcall;

  PFNGLDELETEFRAMEBUFFERSPROC = procedure(n: Integer; framebuffers: PCardinal); stdcall;

  PFNGLBINDFRAMEBUFFERPROC = procedure(target: Cardinal; framebuffer: Cardinal); stdcall;

  PFNGLFRAMEBUFFERTEXTURE2DPROC = procedure(target: Cardinal; attachment: Cardinal; textarget: Cardinal; texture: Cardinal; level: Integer); stdcall;

  PFNGLCHECKFRAMEBUFFERSTATUSPROC = function(target: Cardinal): Cardinal; stdcall;

  PFNGLDRAWARRAYSPROC = procedure(mode: Cardinal; first: Integer; count: Integer); stdcall;

  PFNGLVIEWPORTPROC = procedure(x: Integer; y: Integer; width: Integer; height: Integer); stdcall;

  PFNWGLCREATECONTEXTATTRIBSARBPROC = function(hdc: HDC; shareContext: HGLRC; const attribList: PInteger): HGLRC; stdcall;

function wglCreateContext(hdc: HDC): HGLRC; stdcall; external 'opengl32.dll';

function wglDeleteContext(hglrc: HGLRC): BOOL; stdcall; external 'opengl32.dll';

function wglMakeCurrent(hdc: HDC; hglrc: HGLRC): BOOL; stdcall; external 'opengl32.dll';

function wglGetProcAddress(name: PAnsiChar): Pointer; stdcall; external 'opengl32.dll';

type
  { Visual control kinds. pctNative is appended LAST on purpose: the ordinals
    of the existing kinds must stay stable (they are compared by = / in in
    several hot paths). pctNative marks an OVERLAY entry: a REAL FMX control
    that is rasterized as ONE closed image via PaintTo (same BGRA pipeline
    as pctPNG) and driven by the overlay scan. The pctLabel / pctButton /
    pctPNG / pctEdit kinds are kept for the internal render pipeline; the
    pure-overlay operation only creates pctNative entries. }
  TParticleControlType = (pctLabel, pctButton, pctPNG, pctEdit, pctNative);

  TParticleClickEvent = procedure(Sender: TObject) of object;

  { Extensible effect-type enums. Each is forwarded to the particle shader
    (or the CPU slot reassign) as an int mode so new modes can be added by
    simply appending another ordinal + a matching branch - no signature
    changes anywhere. }

  { Background ambient behaviour (uBgMode): 0 = gentle sin/cos flow field,
    1 = soft central vortex, 2 = slow rising embers, 3 = background off,
    4 = snow-melt: the dust falls as snow, settles on the control top
    edges and heats up there (4x faster near the cursor / hovered control),
    then the bright cyan meltwater slides sideways along the edges until it
    drips off the sides. Simulated and drawn exclusively in a third
    barrier-separated pass (uRenderPass == 2) against the fully rendered
    control image. }
  TParticleBackgroundEffect = (pbeFlowField, pbeVortex, pbeEmbers, pbeNone, pbeSnowMelt);

  { Spawn formation (RenderAndAssignSlot spawn branch): 0 = scatter from
    centre swarm, 1 = implode from far, 2 = rise up from below, 3 = instant
    at home, 4 = spiral in like a whirlpool. }
  TParticleSpawnEffect = (pseSwarmIn, pseImplode, pseRiseUp, pseInstant, pseVortexIn);

  { Despawn dissolution (uDespawnMode): 0 = explode outward, 1 = dissolve up,
    2 = vortex suck inward, 3 = instant fade, 4 = soft-flow into the ambient
    background, 5 = sink down. Modes 1 and 4 fade the particles softly to
    alpha 0 via the per-rect uDespawnFades value while the rest of the screen
    keeps running untouched. }
  TParticleDespawnEffect = (pdeExplodeOut, pdeDissolveUp, pdeVortexSuck, pdeInstant, pdeFlowIntoAmbient, pdeSinkDown);

  { Hover interaction (uHoverMode): how the cursor affects the field.
    POSITIONAL forces apply ONLY to the ambient dust (flags == 0u):
    0 = repel wave (fluid push + gentle swirl around the cursor), 1 = magnet
    pull (soft attraction toward the cursor), 2 = vortex swirl (strong local
    orbit, almost no radial push), 3 = glow only (no positional force at all
    - only the cursor flashlight brightens the dust), 4 = liquid warp (no
    positional force either - the cursor acts through the smooth water-lens
    refraction of the post shader). Ambient dust receives the SAME smooth
    cyan / blue magnetic glow in every mode (0-4); the per-mode styles act
    on bound UI controls only. Bound control particles (flags > 0u) NEVER
    receive a hover force - the cursor acts on the CONTROLS exclusively
    through the liquid-glass post shader (DispatchBlitPass), which refracts
    the final image around uMousePos like a glass lens / water wave. That
    keeps every control pixel-exactly at its home position (no black holes,
    no cracks) while the whole UI below the cursor still reacts fluidly. }
  TParticleHoverEffect = (pheRepelWave, pheMagnetPull, pheVortexSwirl,
    pheGlowOnly, pheLiquidWarp);

  { Morph transition modes (retained for API compatibility): 0 = cloud
    reform (explode + reassemble), 1 = scatter then snap, 2 = wave sweep, 3 =
    instant change. With the 1:1 pixel-particle mapping a text/value change
    is an in-place update that preserves pos/vel, so these modes do not
    drive the rebuild path. }
  TParticleMorphEffect = (pmeCloudReform, pmeScatterSnap, pmeWaveSweep, pmeInstant);

  { Visual UI style (uUIStyle): 0 = pusSolidFluid (the current standard look,
    dense 2x2 body splat + crisp 1x1 text, unchanged), 1 = pusHolographic
    (sci-fi hologram - only every 2nd bound particle, 1x1 dot, scanline wave,
    cool cyan/neon shimmer). Forwarded to the particle compute shader as the
    int uniform uUIStyle every frame, so switching is instant with no mask
    rebuild / SSBO re-upload. }
  TParticleUIStyle = (pusSolidFluid, pusHolographic);

  { One virtual control in the particle UI. Kept on the UI thread; the
    render thread only reads the composited BGRA mask plus per-control
    hover/visible state. }
  TParticleControl = record
    Name: string;
    CtlType: TParticleControlType;
    Bounds: TRect;             // window pixels, top-left origin
    Text: string;
    Color: Cardinal;           // packed 0xAARRGGBB (FMX TAlphaColor layout)
    OnClick: TParticleClickEvent;
    OnChange: TNotifyEvent;    // retained for pipeline compatibility (unused
                               // in pure-overlay operation)
    BGRA: TBytes;              // for pctPNG / pctNative: BGRA bytes (ImgW*ImgH*4)
    ImgW: Integer;
    ImgH: Integer;
    Hovered: Boolean;
    Visible: Boolean;
    // Per-control morph request (replaces the old single global FMorphControlIdx
    // + FMorphGentle). Set by the overlay scan (state-hash change / capture)
    // and by focus moves (MouseDown). RebuildLayoutMaskIfNeeded loops over
    // ALL controls every frame and renders + uploads every flagged one in
    // the SAME frame - so a keystroke in the
    // edit AND the mirrored label OnChange both rebuild together, instead of
    // the label's request overwriting the edit's (the FMorphControlIdx race).
    // ExplodeOnRebuild = AExplode passed to RenderAndAssignSlot: True = cloud
    // reform (button caption morph), False = gentle retarget (typing /
    // backspace / caret). Protected by FControlsLock.
    NeedsRebuild: Boolean;
    ExplodeOnRebuild: Boolean;
    // Slot isolation (1:1 pixel mapping): every control owns a
    // non-overlapping block of the SSBO sized EXACTLY to its own pixel
    // area (SlotW * SlotH). Pixel (X, Y) of the control is permanently
    // bound to the particle index SlotStart + (Y * SlotW + X), so a
    // morph / spawn / despawn of ONE control touches ONLY its own block
    // and no particle ever flies between a label, a button and a PNG.
    // The block is computed by RecomputeSlotLayout (sum of all control
    // areas after the ambient pool) and is stable across live updates.
    SlotStart: Cardinal;
    SlotW: Cardinal;           // pixel width of the control's 1:1 block
    SlotH: Cardinal;           // pixel height of the control's 1:1 block
    SlotCapacity: Cardinal;    // SlotW * SlotH (exact particle count owned)
    // Despawn: when the overlay detects a Visible True->False edge (or a
    // registration teardown dissolves the entry) the control is not deleted
    // immediately - Despawning=True + DespawnTimer=DESPAWN_DURATION tell the
    // shader (via uDespawnRects / uDespawnFades) to let this control's bound
    // particles lose their spring, drift apart and fade. When the timer hits
    // 0 the entry is retired (overlay) or removed for real.
    Despawning: Boolean;
    DespawnTimer: Single;
    // === Overlay: mirror of a REAL FMX control (RegisterOverlayControl) ===
    // For overlay entries this reference drives the UI-thread scan: every
    // scan recomputes the effective visibility (IsEffectivelyVisible over
    // the WHOLE parent chain), the state hash and arms spawn / despawn.
    Control: TControl;
    IsOverlay: Boolean;
    // Overlay state hash of the last capture (position, size, visible, text
    // plus the extended standard-control values: TTrackBar/TProgressBar
    // Value rounded to 1 decimal, TMemo Lines.Text + ViewportPosition).
    // A changed hash triggers a throttled re-capture (gentle morph).
    LastStateHash: Cardinal;
    // GetTickCount of the last PaintTo capture - per-control 50 ms throttle.
    LastCaptureTick: Cardinal;
    // Effective visibility at the previous scan. A True->False edge starts
    // the despawn (smoke cloud), a False->True edge takes a one-time
    // PaintTo snapshot and spawns with the configured spawn effect
    // (default pseSwarmIn). Registered-hidden entries stay dormant until
    // the control is really shown.
    PrevEffVisible: Boolean;
  end;

  { One multi-despawn slot: the FControls index of a control whose particles
    are currently dissolving + the countdown in seconds. Up to
    MAX_DESPAWN_SLOTS run in parallel so a hidden TPanel dissolves all of
    its children in the SAME frame (one shared smoke cloud). }
  TDespawnSlot = record
    Active: Boolean;
    ControlIdx: Integer;
    Timer: Single;
  end;

  { FIFO of pending spawn requests (FControls indices). NAMED dynamic-array
    type on purpose: two anonymous "array of Integer" declarations are
    distinct types in Delphi and assigning a Copy() of one to the other
    fails with E2008 Incompatible Types. With a named type both the field
    and the local snapshot (RebuildLayoutMaskIfNeeded) share one type. }
  TSpawnQueue = array of Integer;

  TFormParticleizer = class(TSkiaCustomThreadedBase)
  private
    { Dummy window + GL context (created and owned by the render thread) }
    FDummyWnd: HWND;
    FDummyDC: HDC;
    FGLContext: HGLRC;
    FGLReady: Boolean;
    FGLFailed: Boolean;
    FErrorMsg: string;
    FOverlayScanAccum: Double;

    { GL resources }
    FOutputTex: Cardinal;
    FParticleSSBO: Cardinal;
    FActiveParticleCount: Cardinal;  // particles simulated this frame (ambient pool + all control blocks)
    FAllocatedParticles: Cardinal;   // SSBO / CPU staging capacity, grows on demand (no upper limit)
    FTexWidth: Integer;             // actual GL texture size (== FSimWidth)
    FTexHeight: Integer;            // actual GL texture size (== FSimHeight)

    { Dynamic simulation resolution (oriented on uSkiaGPULiquid). FView* is
      the on-screen client size; FSim* is the resolution the compute
      shaders, the output texture, the PBOs and the layout mask run at.
      Above the fullscreen threshold FSim = Round(FView *
      SimResolutionScale), which shrinks PBO DMA, the decay pass and the
      dispatch proportionally. The finished GPUImg is upscaled to
      (ViewW, ViewH) via TSkSamplingOptions.Low in RenderEffect. }
    FViewWidth: Integer;
    FViewHeight: Integer;
    FSimWidth: Integer;
    FSimHeight: Integer;
    FWasMouseDown: Boolean;

    { CPU-side mirror of the SSBO (32 bytes per particle) so the UI
      thread can build the layout mask and the render thread can reassign
      bound particles without map/unmap churn. }
    FParticleCPU: TBytes;
    FBoundStart: Cardinal;
    FBoundCount: Cardinal;
    FAmbientCount: Cardinal;

    { Shader programs + uniform locations }
    FParticleProgram: Cardinal;
    FDecayProgram: Cardinal;
    { Liquid-glass post program: the final screen shader. It samples the
      finished uOutput texture with a continuous UV warp around uMousePos
      (glass lens / water ripple + chromatic aberration + glossy highlight)
      and renders into FPostTex, which the PBO readback then hands to Skia. }
    FBlitProgram: Cardinal;
    FLocB_Tex: Integer;
    FLocB_Resolution: Integer;
    FLocB_MousePos: Integer;
    FLocB_Time: Integer;
    FLocB_HoverGlow: Integer;
    FLocB_HoverMode: Integer;
    FLocP_DeltaTime: Integer;
    FLocP_Resolution: Integer;
    FLocP_MousePos: Integer;
    FLocP_MouseVel: Integer;
    FLocP_ClickPulse: Integer;
    FLocP_ClickPos: Integer;
    FLocP_HoverRect: Integer;
    FLocP_HoverGlow: Integer;
    FLocP_HoverRunnerGlow: Integer;  // uHoverRunnerGlow: 0..1 envelope of the
                                     // continuous LED rim runner while hovering
                                     // a large (>= 55 x 22 px) control
    FLocP_FocusRect: Integer;      // uFocusRect: sim-space rect of the focused pctEdit (-1 = none)
    FLocP_FocusGlow: Integer;      // uFocusGlow: subtle rim brightness for the focused edit
    FLocP_CursorRect: Integer;     // uCursorRect: sim-space caret strip of the focused edit (-1 = off-phase / none)
    FLocP_CursorBlink: Integer;    // uCursorBlink: smooth 0..1 caret glow envelope (0.5 s blink)
    FLocP_UIStyle: Integer;        // uUIStyle: visual style (0=SolidFluid, 1=Holographic)
    FLocP_RenderPass: Integer;     // uRenderPass: 0 = physics + body/dust writes, 1 = text pixels only, 2 = snow/meltwater
    FLocP_ParticleCount: Integer;
    FLocP_Time: Integer;
    FLocP_AmbientCount: Integer;   // uAmbientCount: ACTIVE ambient dust count (pool * AmbientDensity)
    FLocP_BtnClickFlash: Integer;     // uBtnClickFlash: decaying edge flash on clicked button
    FLocP_DespawnRects: Integer;      // uDespawnRects[8]: sim-space rects of ALL despawning controls
    FLocP_DespawnFades: Integer;      // uDespawnFades[8]: per-control fade 1.0 -> 0.0 over DESPAWN_DURATION
    FLocP_DespawnCount: Integer;      // uDespawnCount: how many despawn slots are active this frame
    FLocP_SpringK: Integer;           // uSpringK: bound particle spring stiffness
    FLocP_MouseForce: Integer;        // uMouseForce: fluid mouse swirl strength
    FLocP_BgMode: Integer;            // uBgMode: background effect mode (0-3)
    FLocP_HoverMode: Integer;         // uHoverMode: hover interaction mode (0-4)
    FLocP_DespawnMode: Integer;       // uDespawnMode: despawn effect mode (0-3)
    FLocD_Resolution: Integer;
    FLocD_DecayFactor: Integer;
    FLocD_ParticleCount: Integer;  // uParticleCount: forwarded to both compute shaders

    { Liquid-glass post pass resources: FPostTex is the final image the
      screen shader renders into (the PBO readback reads THIS texture when
      FPostReady is True, otherwise it falls back to FOutputTex). FBlitFBO
      targets it; FVAO satisfies the core-profile requirement that one
      vertex array is bound for the attribute-less fullscreen triangle. }
    FPostTex: Cardinal;
    FBlitFBO: Cardinal;
    FVAO: Cardinal;
    FPostFBOOk: Boolean;           // glCheckFramebufferStatus was complete
    FPostReady: Boolean;           // post pass usable this frame (else readback from FOutputTex)

    { GL function pointers (loaded once in LoadGLFunctions) }
    glCreateShader: PFNGLCREATESHADERPROC;
    glDeleteShader: PFNGLDELETESHADERPROC;
    glShaderSource: PFNGLSHADERSOURCEPROC;
    glCompileShader: PFNGLCOMPILESHADERPROC;
    glGetShaderiv: PFNGLGETSHADERIVPROC;
    glGetShaderInfoLog: PFNGLGETSHADERINFOLOGPROC;
    glCreateProgram: PFNGLCREATEPROGRAMPROC;
    glAttachShader: PFNGLATTACHSHADERPROC;
    glLinkProgram: PFNGLLINKPROGRAMPROC;
    glDeleteProgram: PFNGLDELETEPROGRAMPROC;
    glGetProgramiv: PFNGLGETPROGRAMIVPROC;
    glGetProgramInfoLog: PFNGLGETPROGRAMINFOLOGPROC;
    glUseProgram: PFNGLUSEPROGRAMPROC;
    glGetUniformLocation: PFNGLGETUNIFORMLOCATIONPROC;
    glUniform1f: PFNGLUNIFORM1FPROC;
    glUniform2f: PFNGLUNIFORM2FPROC;
    glUniform4f: PFNGLUNIFORM4FPROC;
    glUniform1i: PFNGLUNIFORM1IPROC;
    glUniform1ui: PFNGLUNIFORM1UIPROC;
    glUniform1fv: PFNGLUNIFORM1FVPROC;
    glUniform4fv: PFNGLUNIFORM4FVPROC;
    glDispatchCompute: PFNGLDISPATCHCOMPUTEPROC;
    glMemoryBarrier: PFNGLMEMORYBARRIERPROC;
    glGenBuffers: PFNGLGENBUFFERSPROC;
    glDeleteBuffers: PFNGLDELETEBUFFERSPROC;
    glBindBuffer: PFNGLBINDBUFFERPROC;
    glBufferData: PFNGLBUFFERDATAPROC;
    glBufferSubData: PFNGLBUFFERSUBDATAPROC;
    glBindBufferBase: PFNGLBINDBUFFERBASEPROC;
    glMapBufferRange: PFNGLMAPBUFFERRANGEPROC;
    glUnmapBuffer: PFNGLUNMAPBUFFERPROC;
    glGenTextures: PFNGLGENTEXTURESPROC;
    glDeleteTextures: PFNGLDELETETEXTURESPROC;
    glBindTexture: PFNGLBINDTEXTUREPROC;
    glTexParameteri: PFNGLTEXPARAMETERIPROC;
    glTexStorage2D: PFNGLTEXSTORAGE2DPROC;
    glActiveTexture: PFNGLACTIVETEXTUREPROC;
    glBindImageTexture: PFNGLBINDIMAGETEXTUREPROC;
    glClearBufferData: PFNGLCLEARBUFFERDATAPROC;
    glGetTexImage: PFNGLGETTEXIMAGEPROC;
    glGenVertexArrays: PFNGLGENVERTEXARRAYSPROC;
    glDeleteVertexArrays: PFNGLDELETEVERTEXARRAYSPROC;
    glBindVertexArray: PFNGLBINDVERTEXARRAYPROC;
    glGenFramebuffers: PFNGLGENFRAMEBUFFERSPROC;
    glDeleteFramebuffers: PFNGLDELETEFRAMEBUFFERSPROC;
    glBindFramebuffer: PFNGLBINDFRAMEBUFFERPROC;
    glFramebufferTexture2D: PFNGLFRAMEBUFFERTEXTURE2DPROC;
    glCheckFramebufferStatus: PFNGLCHECKFRAMEBUFFERSTATUSPROC;
    glDrawArrays: PFNGLDRAWARRAYSPROC;
    glViewport: PFNGLVIEWPORTPROC;
    wglCreateContextAttribsARB: PFNWGLCREATECONTEXTATTRIBSARBPROC;

    { PBO ping-pong for async glGetTexImage (GPU->RAM transfer overlaps
      with the next frame's compute work; removes the pipeline stall). }
    FPBOs: array[0..1] of Cardinal;
    FPBOSize: NativeInt;
    FPBOIndex: Integer;
    FPBOHasData: Boolean;

    { CPU-side pixel buffer that RenderEffect hands to Skia }
    FPixelBuffer: TBytes;

    { Resize flag (UI thread writes, render thread consumes) }
    FResizePending: Boolean;
    FGLLock: TCriticalSection;

    { Mouse / click state (UI thread writes, render thread reads under
      FMouseLock) }
    FMouseLock: TCriticalSection;
    FMouseX: Single;
    FMouseY: Single;
    FMouseDX: Single;
    FMouseDY: Single;
    // Soft temporal hover fading (render thread writes in
    // ApplyMouseStateUniforms, read only there - no lock needed).
    // FCurrentHoverGlow eases toward FHoverGlowStrength while the cursor is
    // inside the form (FMouseX >= 0) and toward 0.0 on DoMouseLeave,
    // COMPLETELY independent of what sits under the cursor - uploaded as
    // uHoverGlow so the flashlight / mode colours / LED runner fade in and
    // out smoothly everywhere instead of snapping on at control edges.
    // FHoverRunnerGlow eases 0 -> 1 ONLY while the hovered control is large
    // and rectangular (Bounds >= HOVER_RUNNER_MIN_W x HOVER_RUNNER_MIN_H) -
    // uploaded as uHoverRunnerGlow to drive the continuous LED rim runner.
    FCurrentHoverGlow: Single;
    FHoverRunnerGlow: Single;
    // Mouse position in SIM pixels, cached by ApplyMouseStateUniforms (which
    // already scales view -> sim) for DispatchBlitPass. Same render thread,
    // written directly after the uniform upload - no extra lock needed.
    FMouseSimX: Single;
    FMouseSimY: Single;
    FClickPulse: Single;
    FClickX: Single;
    FClickY: Single;
    FHoveredIndex: Integer;
    // FBtnClickFlash: decaying 1.0 -> 0.0 pulse set when a BUTTON is clicked.
    // Drives the uBtnClickFlash uniform so the button's edge particles flash
    // bright briefly without a global shockwave. Protected by FMouseLock.
    FBtnClickFlash: Single;
    // pctEdit focus + blinking caret. FFocusedIndex is the index into FControls
    // of the currently focused edit (-1 = none). Set by MouseDown (UI thread)
    // when an edit is clicked, cleared when anything else is clicked. The render
    // thread ticks FCursorBlinkAccum; every 0.5 s it toggles FCursorOnPhase and,
    // if an edit is focused, triggers a GENTLE morph so the '|' caret (appended
    // to the text in RenderControlToCanvas) appears/disappears as real particles.
    // FFocusedIndex / FCursorOnPhase are written under FMouseLock; the render
    // thread reads them lock-free in RenderControlToCanvas (aligned int / 1-byte
    // bool = no torn read on x86/x64; a one-frame-stale caret is harmless).
    FFocusedIndex: Integer;
    FCursorBlinkAccum: Single;
    FCursorOnPhase: Boolean;
    // Multi-despawn slots: up to MAX_DESPAWN_SLOTS controls can dissolve at
    // the same time. Hiding a container (TPanel / TLayout / ...) makes
    // IsEffectivelyVisible flip for every child in the SAME overlay scan,
    // so all of them get a slot and vanish as ONE shared smoke cloud. Each
    // slot holds the FControls index of a despawning control + the countdown
    // (seconds). The render thread ticks the timers (TickDespawn); a slot at
    // 0 completes the removal and a full reassign reclaims the particles.
    // Protected by FControlsLock.
    FDespawnSlots: array[0..MAX_DESPAWN_SLOTS - 1] of TDespawnSlot;

    { Virtual controls (UI thread owns the list, render thread reads via
      FControlsLock) }
    FControls: array of TParticleControl;
    FControlsLock: TCriticalSection;

    { Layout mask (BGRA, FTexWidth * FTexHeight * 4) }
    FLayoutMask: TBytes;
    FLayoutDirty: Boolean;
    // FSpawnQueue: pending spawn requests (FControls indices, FIFO). Set by
    // the overlay scan for controls that just became visible / were newly
    // registered. RebuildLayoutMask-
    // IfNeeded pops and processes them (RenderAndAssignSlot spawn=True +
    // UploadSlot) - one per control, SEVERAL per frame if several controls
    // were added / shown at once (e.g. a freshly registered TPanel with many
    // children). Protected by FLayoutMaskLock.
    FSpawnQueue: TSpawnQueue;
    FLayoutMaskLock: TCriticalSection;

    { === Real-control overlay (UI thread) =================================
      A hidden message-only window + WM_TIMER drives ScanOverlayControls on
      the UI thread. The scan mirrors REAL FMX controls into the particle
      field: PaintTo snapshots (with a temporary Opacity := 1.0), effective
      visibility over the full parent chain (IsEffectivelyVisible), state-
      hash change detection (50 ms throttle per control) and spawn / despawn
      transitions. All UI-thread only; the render thread only ever sees the
      usual FControls records. }
    FOverlayWnd: HWND;                 // message-only window (UI thread)
    FOverlayWndProc: Pointer;          // MakeObjectInstance trampoline
    FOverlayClassName: AnsiString;     // per-instance window class name
    FOverlayScanIntervalMS: Integer;   // WM_TIMER period (default 100 ms)
    FHideUnderlyingControls: Boolean;  // True -> hide real controls at Opacity 0.001
    // Immediate input refresh: True while an OVERLAY_FORCE_MSG posted by the
    // WH_GETMESSAGE input hook is still queued - the next input event is
    // coalesced into the pending one instead of flooding the queue during a
    // drag. UI-thread only (scan, hook proc and force handler all run there).
    FForceScanQueued: Boolean;
    // True while the one-shot post-dispatch re-capture timer (25 ms) is
    // armed - Memo text selections / grid cell marks are painted by FMX only
    // after the first paint cycle, so the timer guarantees a second capture.
    // UI-thread only.
    FRecaptureTimerArmed: Boolean;
    // Registered layout containers (TPanel / TLayout / TGroupBox / TTabItem /
    // TScrollBox). Containers are pure recursion gates - they get no own
    // entry; the scan auto-registers their (new) children. UI-thread only,
    // no lock needed (register / unregister / scan all run there).
    FOverlayContainers: array of TControl;

    { Offscreen Win32 DIB used to rasterize virtual controls into the
      BGRA mask via pure GDI (no FMX canvas in the render thread). }
    FDIB: HBITMAP;
    FDIBDC: HDC;
    FDIBBits: Pointer;
    FDIBInfo: TBitmapInfo;

    { Configuration }
    FAmbientDensity: Single;
    FTrailPersistence: Single;
    { Live-tunable effect parameters (all forwarded to the particle shader
      as uniforms every frame, so changing them at runtime needs no mask
      rebuild or SSBO re-upload - zero stutter). }
    FSpringStiffness: Single;     // -> uSpringK (bound particle spring force)
    FHoverGlowStrength: Single;   // target of the soft-faded uHoverGlow
                                  // (FCurrentHoverGlow eases toward this while
                                  // the cursor is inside the form)
    FMouseRepelForce: Single;     // -> uMouseForce (fluid swirl strength)
    FSimResolutionScale: Single;  // fullscreen sim downscale (0.75 default)
    FBackgroundEffect: TParticleBackgroundEffect;  // -> uBgMode
    FHoverEffect: TParticleHoverEffect;            // -> uHoverMode
    FSpawnEffect: TParticleSpawnEffect;            // CPU spawn branch (real appear only)
    FDespawnEffect: TParticleDespawnEffect;        // -> uDespawnMode
    FMorphEffect: TParticleMorphEffect;            // retained for API compatibility;
                                                   // the 1:1 in-place rebuild keeps
                                                   // pos/vel, so no scatter is applied
    FUIStyle: TParticleUIStyle;                     // -> uUIStyle (visual style)

    { Internal methods - GL setup (render thread only) }
    function InitOffscreenGL: Boolean;
    procedure CleanupOffscreenGL;
    procedure LoadGLFunctions;
    function CompileShader(AShaderType: Cardinal; const ASrc: AnsiString): Cardinal;
    function LinkProgram(const AShaders: array of Cardinal): Cardinal;
    procedure InitShaders;
    procedure InitGLResources;
    procedure ResizeTextures(NewW, NewH: Integer);
    { EnsureSSBOCapacity: grows the SSBO and the CPU staging array to hold
      ATotalRequired particles when the current FAllocatedParticles capacity
      is too small. The new capacity is Round(ATotalRequired * 1.25) - there
      is NO artificial upper limit in Pascal code. Returns True when a
      reallocation happened, in which case the whole active prefix must be
      re-uploaded (the GPU-side buffer contents are undefined after
      glBufferData). The CPU mirror keeps its existing particle state; only
      the appended tail is zeroed. }
    function EnsureSSBOCapacity(ATotalRequired: Cardinal): Boolean;
    { RecomputeSlotLayout: derives the dynamic SSBO layout from the live
      control list - the ambient dust pool (one particle per simulation
      pixel) followed by one block per control sized EXACTLY to its own
      pixel area (SlotW * SlotH), where SlotW/SlotH are the control bounds
      scaled view->sim. Stores SlotStart/SlotW/SlotH/SlotCapacity in every
      control record and FActiveParticleCount = sum(control areas) +
      AmbientParticleCount. Grows the SSBO via EnsureSSBOCapacity when the
      total exceeds the allocated capacity. Returns True when the layout
      CHANGED in any way (SSBO reallocated, any control's block moved /
      resized, or a block was allocated for the first time) - the caller
      must then rebuild + re-upload the affected content, so freshly
      allocated blocks are fully initialized in the same frame. }
    function RecomputeSlotLayout: Boolean;
    procedure UploadSSBO;
    { UploadSlot: partial glBufferSubData upload of a single control's slot
      [SlotStart .. SlotStart+SlotCap). Used by morph / spawn / despawn so
      only the affected control's particles are refreshed on the GPU -
      every other slot and the ambient pool stay untouched. }
    procedure UploadSlot(SlotStart, SlotCap: Cardinal);

    { Compute FSimWidth/FSimHeight from the current view size. Called every
      frame from RenderEffect (and once from InitOffscreenGL) so the
      resolution scaling tracks the live window size. }
    procedure UpdateSimResolution(ViewW, ViewH: Integer);

    { Render-thread work }
    procedure DispatchComputeFrame(DeltaTime, TimeSec: Double);
    procedure DispatchDecayPass;
    { DispatchBlitPass: the LIQUID-GLASS SCREEN SHADER. Draws the finished
      uOutput texture into FPostTex through a fullscreen triangle, sampling
      it with a continuous mode-specific UV warp around uMousePos inside a
      110 px radius (140 px for the liquid-warp mode; smoothstep falloff to
      exactly zero at the rim): 0 = liquid-glass lens + water rings + 3-5 px
      chromatic aberration + cyan/white rim, 1 = gravitational contraction +
      neon glow, 2 = liquid vortex rotation + prismatic hue shift,
      3 = pure holographic aura, 4 = liquid warp (smooth water-lens + ripple
      refraction with screen/texture-aligned mouse Y, subtle chromatic
      aberration). Because the warp acts on the SAMPLED UVs - not on
      particle positions - the whole UI below the cursor refracts fluidly
      while every control particle stays exactly on its home pixel: zero
      black holes, razor-sharp text, theme-independent. }
    procedure DispatchBlitPass(TimeSec: Double);
    { ApplyMouseStateUniforms: uploads mouse / hover / focus / caret /
      despawn uniforms to the particle program. ADeltaTime drives the soft
      TEMPORAL hover fading: FCurrentHoverGlow eases toward
      FHoverGlowStrength while the cursor is inside the form and toward 0.0
      on leave (no snap at control edges, background and controls alike);
      FHoverRunnerGlow eases 0 -> 1 while the hovered control is large
      (>= 55 x 22 px) and feeds the continuous LED rim runner. }
    procedure ApplyMouseStateUniforms(ADeltaTime: Double);

    { Layout mask }
    procedure RebuildLayoutMaskIfNeeded;
    procedure RenderControlToCanvas(const ACtl: TParticleControl; AIndex: Integer);
    procedure MarkLayoutDirty;
    { QueueSpawn: append a spawn request (FControls index) to FSpawnQueue.
      RebuildLayoutMaskIfNeeded (render thread) pops the queue and scatters
      each requested control's slot (swarm formation). Protected by
      FLayoutMaskLock. Call it WITHOUT holding FControlsLock. }
    procedure QueueSpawn(AIdx: Integer);
    { FixAlphaMask: walks the GDI DIB and marks every non-pure-black pixel
      opaque (alpha = $FF) and every pure-black pixel transparent, then copies
      the result into FLayoutMask. Called AFTER the caller has cleared the
      DIB to black and painted control(s) into it. This turns labels into
      pure text silhouettes (black rect + white text -> only text survives)
      and keeps buttons fully opaque. For PNG / native controls (AIsPNG=True)
      the gate uses the SOURCE alpha channel (preserved by StretchDIBits'
      SRCCOPY) with the alpha > 10 rule of the 1:1 pixel scan (plus a
      non-black fallback) so faint anti-aliased edges / glows AND
      pure-black-but-opaque logo pixels survive instead of being dropped by
      the pure-black RGB check. }
    procedure FixAlphaMask(AIsPNG: Boolean = False);

    { Particle reassignment }
    { ReassignParticlesFromMask: FULL rebuild - recomputes the dynamic slot
      layout (one block per control sized to its own pixel area), reseeds
      the ambient pool, paints every visible control to the DIB and binds
      every opaque pixel to its fixed index SlotStart + (Y * SlotW + X),
      then uploads the whole active prefix. Called on resize / initial
      load / despawn completion. }
    procedure ReassignParticlesFromMask;
    { RenderAndAssignSlot: paints ONLY the control at AIndex to the DIB,
      scans the control's own rect and binds EVERY pixel to the particle at
      the FIXED index SlotStart + (Y * SlotW + X). Pixels with alpha > 10
      become active particles; pixels with alpha <= 10 keep their index but
      stay flags = 0 (inactive/invisible). AMorph=True is the IN-PLACE live
      update path (trackbar drag / progress fill / typing): home, color and
      flags are refreshed per (X, Y) while pos and vel of the running
      particles are PRESERVED - no spawn/despawn, no scatter. ASpawn=True
      scatters the active particles around the control centre (swarm
      formation) and is used ONLY when a control really appears. AExplode
      is retained for signature compatibility; the in-place path never
      scatters, because with the pixel-stable mapping a text/value change
      must not move any particle. Does NOT upload - caller uploads via
      UploadSlot / UploadSSBO.
      SHARP-TEXT OVERRIDE: EVERY visible pixel of a TCheckBox /
      TRadioButton (their caption + check mark / radio dot sit directly on
      transparent ground) is forced to flags = 2 (pixel-exact 1x1 splat) -
      the flat inner areas must not be classified as body (2x2 splat),
      which would blow up the glyphs. }
    procedure RenderAndAssignSlot(AIndex: Integer; AMorph: Boolean; ASpawn: Boolean; AExplode: Boolean = True);
    procedure SeedAmbientParticles(StartIdx, EndIdx: Integer);

    { Controls }
    { TryArmDespawnSlot: arms a despawn slot for FControls[AIdx] (multi-
      despawn capable). Caller MUST hold FControlsLock. Returns False when
      all MAX_DESPAWN_SLOTS slots are busy - the caller (overlay scan)
      simply retries on the next scan; NO completion fallback happens here
      because completing a control shifts FControls indices and must never
      occur inside an index loop. }
    function TryArmDespawnSlot(AIdx: Integer): Boolean;
    { CancelDespawnForIndex: frees a running despawn slot (the control came
      back mid-fade, e.g. a Visible False->True edge) so its particles
      re-bind and swarm in instead of dissolving. Caller MUST hold
      FControlsLock. }
    procedure CancelDespawnForIndex(AIdx: Integer);
    { CompleteDespawnAt: caller MUST hold FControlsLock. Removes
      FControls[ARemoveIdx] from the array (shifting successors down) and
      fixes every despawn slot index (deactivates the slot that owned the
      removed control, decrements the ones after it). The caller is
      responsible for calling AdjustIndicesAfterRemoval + MarkLayoutDirty
      AFTER releasing the lock (to respect lock ordering with FLayoutMaskLock
      and FMouseLock). }
    procedure CompleteDespawnAt(ARemoveIdx: Integer);
    { AdjustIndicesAfterRemoval: a control was removed at ARemoveIdx and
      successors shifted down by one - fix FHoveredIndex / FFocusedIndex
      (under FMouseLock) and the pending FSpawnQueue entries (under
      FLayoutMaskLock) so no stale index points at the wrong control. }
    procedure AdjustIndicesAfterRemoval(ARemoveIdx: Integer);
    { TickDespawn: called from RenderEffect each frame to count down ALL
      active despawn timers and complete them as they elapse. Overlay entries
      whose FMX control still exists are only RETIRED (kept dormant, own
      particle block zeroed + uploaded, no layout rebuild); virtual controls
      and entries whose control is being destroyed are removed for real. }
    procedure TickDespawn(DeltaTime: Double);

    { === Overlay: real-control mirroring (UI thread) ====================== }
    { IsEffectivelyVisible: True only if the control AND every ancestor up
      the parent chain have Visible = True. Hiding a TPanel therefore hides
      all of its children at once. }
    function IsEffectivelyVisible(AControl: TControl): Boolean;
    { IsLayoutContainerClass: the whitelist of REAL layout containers the
      scan recurses into. Everything else (TButton, TTrackBar, TProgressBar,
      TMemo, TEdit, TImage, ...) is captured as ONE closed PaintTo control -
      its internal style sub-controls are never scanned (no duplicates). }
    function IsLayoutContainerClass(AControl: TControl): Boolean;
    { IsSameOrChildOf: True if AControl is ARoot itself or sits anywhere in
      ARoot's subtree (Parent-chain walk). Used by UnregisterOverlayControl
      to dissolve a whole subtree with one call. }
    function IsSameOrChildOf(AControl, ARoot: TControl): Boolean;
    { OverlayStateHash: change-detection hash over position, size, effective
      visibility and text - EXTENDED for standard controls:
      TCustomTrack (TTrackBar) / TProgressBar -> Value rounded to 1 decimal
      so continuous dragging stays smooth; TMemo -> Lines.Text plus the
      scroll position (ViewportPosition, 1 decimal) plus SelStart /
      SelLength (text selection); TCustomEdit -> Text plus SelStart /
      SelLength. }
    function OverlayStateHash(AControl: TControl; AEffectiveVisible: Boolean): Cardinal;
    { OverlayHostLocalRect: the control's absolute rect translated into the
      host's local pixel space (the coordinate system of Bounds). }
    function OverlayHostLocalRect(AControl: TControl): TRect;
    { CaptureOverlayControlBGRA: one PaintTo snapshot of the real control at
      temporary Opacity := 1.0, extracted as BGRA bytes (same memory layout
      as the GDI DIB path, so it flows through the pctPNG render pipeline).
      Afterwards the control is hidden again via Opacity := 0.001 (only when
      HideUnderlyingControls = True) or its original opacity is restored -
      Visible is NEVER touched (it is the app's signal channel). }
class function CaptureOverlayControlBGRA(
  AControl: TControl; out ABGRA: TBytes; out AW, AH: Integer): Boolean;
    { CaptureTImageBGRA: TImage fast-path - draws TImage.Bitmap directly onto
      a transparent TBitmap via Canvas.DrawBitmap and reads its REAL BGRA
      pixels (including the true alpha channel), bypassing the two-pass
      PaintTo reconstruction that often misses TImage content entirely. }
class function CaptureTImageBGRA(
  AImage: TImage; out ABGRA: TBytes; out AW, AH: Integer): Boolean;
    { ScanOverlayControls: one UI-thread overlay pass (WM_TIMER). Detects
      visibility edges (spawn / despawn), auto-registers new children of
      registered containers and re-captures controls whose state hash
      changed (throttled to one PaintTo per 50 ms per control). }
    procedure ScanOverlayControls;
    { CollectNewOverlayChildren: registers controls that were added at
      runtime under already-registered containers AND performs the
      recursive auto-scan over the WHOLE parent form (excluding the
      overlay itself and unnamed internal style objects), so every
      visible control on the form is mirrored automatically - nothing
      is forgotten ("a control is newly created" -> it spawns like any
      new control). Caller MUST hold FControlsLock (entries are
      appended). }
    procedure CollectNewOverlayChildren;
    procedure CollectChildrenRecursive(AContainer: TControl);
    { AddOverlayContainer: remember a layout container for the child auto-
      scan (dedup by object identity, UI thread only). }
    procedure AddOverlayContainer(AControl: TControl);
    { FindOverlayIndex: FControls index of the entry mirroring AControl, or
      -1. Takes FControlsLock itself (Windows critical sections are
      reentrant, so callers that already hold the lock stay safe). }
    function FindOverlayIndex(AControl: TControl): Integer;
    { RegisterOverlayEntry: appends a pctNative entry for AControl.
      PrevEffVisible starts False so the first scan spawns it. }
    function RegisterOverlayEntry(AControl: TControl): Integer;
    { Overlay window (UI thread): hidden message-only window + WM_TIMER
      driving the scan; fully torn down in ShutdownOverlayWindow. }
    procedure EnsureOverlayWindow;
    procedure ShutdownOverlayWindow;
    procedure OverlayWndProc(var Msg: TMessage);

    { === Immediate input refresh (UI thread) ==============================
      WH_GETMESSAGE observer + zero-delay re-capture. The unit-level hook
      (ParticleizerInputHookProc) watches mouse clicks, left-button drag
      moves, the wheel and keyboard events and calls
      QueueImmediateOverlayRefresh, which posts a coalesced OVERLAY_FORCE_MSG
      to the overlay message-only window. OverlayWndProc handles it with
      ForceImmediateOverlayRefresh: the control under the cursor AND
      Screen.ActiveControl are marked dirty by IMMEDIATELY capturing them
      (PaintTo, bypassing the throttled hash scan) and flagging both
      NeedsRebuild - the render thread rebuilds + uploads their blocks in
      the very next frame, so selections / scroll positions / check states
      appear in the particle overlay without delay. The posted message is
      processed AFTER the input message was dispatched, so a click is
      captured in its post-click state. }
    { EnsureInputHook / ReleaseInputHook: register / unregister this host
      with the shared unit-level WH_GETMESSAGE hook (first host installs
      it, last host unhooks it). UI thread only, ref-counted. }
    procedure EnsureInputHook;
    procedure ReleaseInputHook;
    { QueueImmediateOverlayRefresh: mark one input event dirty - post
      OVERLAY_FORCE_MSG (coalesced via FForceScanQueued). Called from the
      hook proc; cheap enough for drag-rate WM_MOUSEMOVE traffic. }
    procedure QueueImmediateOverlayRefresh;
    { ForceImmediateOverlayRefresh: OVERLAY_FORCE_MSG handler - recapture
      the control under the cursor + Screen.ActiveControl NOW (no locks
      held during PaintTo, same discipline as scan phase 2) and flag both
      NeedsRebuild for the next render frame. Arms the 25 ms one-shot
      post-dispatch re-capture timer afterwards (FMX paints Memo text
      selections / grid cell marks only after the first paint cycle). }
    procedure ForceImmediateOverlayRefresh;
    { PerformImmediateTargetCaptures: the shared target collection + capture
      of ForceImmediateOverlayRefresh (control under the cursor + focused
      control -> CaptureOverlayControlNow). Called by the force message AND
      by the 25 ms one-shot re-capture timer. }
    procedure PerformImmediateTargetCaptures;
    { CaptureOverlayControlNow: immediate single-control capture = scan
      phases 2 + 3 for ONE control: throttle check under FControlsLock,
      PaintTo WITHOUT any locks, then apply BGRA / bounds / fresh state
      hash + NeedsRebuild (gentle, no explode) under FControlsLock. }
    procedure CaptureOverlayControlNow(AControl: TControl);
    { FindOverlayControlAt: innermost visible, non-despawning OVERLAY entry
      (real FMX control) whose Bounds contain the overlay-local point, or
      nil. Topmost-first on ties of equal area. }
    function FindOverlayControlAt(AX, AY: Integer): TControl;

    { Setters }
    procedure SetAmbientDensity(const Value: Single);
    procedure SetTrailPersistence(const Value: Single);
    procedure SetOverlayScanIntervalMS(const Value: Integer);
  protected
    procedure UpdateLogic(const DeltaTime: Double); override;
    procedure RenderEffect(const ACanvas: ISkCanvas; const ADest: TRectF; const ATime: Double); override;
    procedure Resize; override;
    procedure MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Single); override;
    procedure MouseMove(Shift: TShiftState; X, Y: Single); override;
    procedure MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Single); override;
    procedure DoMouseLeave; override;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;

    { One-time start: just sets Active := True. The GL setup happens
      lazily in RenderEffect on the render thread. Call this from the UI
      thread after the control has been parented. }
    procedure InitGL;

    { === Real-control overlay (public API, UI thread) ===================== }
    { RegisterOverlayControl: mirror a REAL FMX control into the particle
      field. Layout containers (TPanel / TLayout / TGroupBox / TTabControl /
      TTabItem / TScrollBox) are recursion gates when ARecursive = True:
      their children become individual overlay entries, so hiding the
      container dissolves every child AT THE SAME TIME in one shared smoke
      cloud. Non-container children (TButton, TTrackBar, TProgressBar, TMemo,
      TEdit, ...) are each captured as ONE closed PaintTo control - their
      internal style sub-controls are never scanned (no duplicate style
      sub-controls). New / shown controls spawn with the configured spawn
      effect (default pseSwarmIn). Returns the entry index, or -1
      (containers return -1: they have no own entry).
      NOTE: the overlay holds a plain object reference - the application
      MUST call UnregisterOverlayControl BEFORE freeing the control. }
    function RegisterOverlayControl(AControl: TControl; ARecursive: Boolean = True): Integer;
    { UnregisterOverlayControl: stop mirroring AControl. Its entry - and
      every mirrored descendant's - dissolve with the normal despawn smoke
      and are retired (kept dormant) when the fades complete. }
    procedure UnregisterOverlayControl(AControl: TControl);

    { HitTestButton / HitTestEditable: internal mouse helpers used by
      MouseDown / MouseMove (click pulses + hover state). }
    function HitTestButton(AX, AY: Integer): Integer;
    function HitTestEditable(X, Y: Integer): Integer;

    property AmbientDensity: Single read FAmbientDensity write SetAmbientDensity;
    property TrailPersistence: Single read FTrailPersistence write SetTrailPersistence;
    { Live-tunable parameters. All forwarded to the shader as uniforms every
      frame (or read by UpdateSimResolution / RenderAndAssignSlot), so changing
      them at runtime is instant with no mask rebuild or SSBO re-upload. }
    property SpringStiffness: Single read FSpringStiffness write FSpringStiffness;
    property HoverGlowStrength: Single read FHoverGlowStrength write FHoverGlowStrength;
    property MouseRepelForce: Single read FMouseRepelForce write FMouseRepelForce;
    property SimResolutionScale: Single read FSimResolutionScale write FSimResolutionScale;
    property BackgroundEffect: TParticleBackgroundEffect read FBackgroundEffect write FBackgroundEffect;
    { HoverEffect: cursor interaction mode (pheRepelWave = fluid push like
      water, pheMagnetPull = soft pull toward the cursor, pheVortexSwirl =
      local vortex around the cursor, pheGlowOnly = calm glow with zero
      positional force, pheLiquidWarp = smooth water-lens refraction of the
      whole UI around the cursor). Live-tunable - a single int uniform, no
      rebuild. }
    property HoverEffect: TParticleHoverEffect read FHoverEffect write FHoverEffect;
    property SpawnEffect: TParticleSpawnEffect read FSpawnEffect write FSpawnEffect;
    property DespawnEffect: TParticleDespawnEffect read FDespawnEffect write FDespawnEffect;
    property MorphEffect: TParticleMorphEffect read FMorphEffect write FMorphEffect;
    property UIStyle: TParticleUIStyle read FUIStyle write FUIStyle;
    { HideUnderlyingControls: after each successful PaintTo snapshot the real
      control is hidden with Opacity := 0.001 (NEVER Visible := False - that
      would trigger a despawn of the just-spawned particles). False restores
      the original opacity after each capture (the real control and its
      particles then overlap). Default False. }
    property HideUnderlyingControls: Boolean read FHideUnderlyingControls write FHideUnderlyingControls;
    { OverlayScanIntervalMS: period of the UI-thread overlay scan (WM_TIMER
      based, default 100 ms). Changes take effect immediately. }
    property OverlayScanIntervalMS: Integer read FOverlayScanIntervalMS write SetOverlayScanIntervalMS;
  end;

implementation

type
  { One unit of overlay work for ScanOverlayControls. Phase 1 (classify,
    under FControlsLock) collects the real CONTROLS that need a capture,
    phase 2 (no locks held!) runs the PaintTo snapshots, phase 3 re-finds
    each control BY OBJECT (indices may have shifted through a despawn
    completion on the render thread) and applies the captured bytes. }
  TOverlayWorkItem = record
    CtrlObj: TControl;   // the real control to capture (index-independent)
    Hash: Cardinal;      // state hash snapshot from the classify pass
    Spawn: Boolean;      // True = False->True edge (swarm in), False = hash morph
    OK: Boolean;         // capture succeeded?
    W: Integer;          // captured bitmap size
    H: Integer;
    BGRA: TBytes;        // captured BGRA bytes
  end;

{==============================================================================
  UI-thread input observer (WH_GETMESSAGE, unit level)

  ONE ref-counted message hook serves EVERY TFormParticleizer instance in
  the process: the first host installs it on the UI thread, the last one
  unhooks it (EnsureInputHook / ReleaseInputHook). The filter is tiny -
  8 message IDs and one flag test - and only FLAGS work: the actual
  PaintTo capture runs later, from the coalesced OVERLAY_FORCE_MSG in
  OverlayWndProc, still on the UI thread and AFTER the input message was
  dispatched, so a click is captured in its POST-click state (the flipped
  check mark, not the old one). The hook watches only the input messages
  above; plain hover movement stays with the existing hover machinery.
  All state below is UI-thread only (hook proc, scans,
  registration and teardown all run there) - no lock needed.
==============================================================================}
var
  GInputHook: HHOOK;                            // shared WH_GETMESSAGE hook
  GInputHookRefs: Integer;                      // live observer instances
  GInputObservers: array of TFormParticleizer;  // notified on every input event

function ParticleizerInputHookProc(nCode: Integer; wParam: WPARAM;
  lParam: LPARAM): LRESULT; stdcall;
var
  M: PMsg;
  I: Integer;
begin
  if (nCode >= 0) and (lParam <> 0) then
  begin
    M := PMsg(lParam);
    case M.message of
      WM_LBUTTONDOWN, WM_LBUTTONUP, WM_RBUTTONDOWN,
      WM_MOUSEWHEEL, WM_KEYDOWN, WM_KEYUP, WM_CHAR:
        for I := 0 to High(GInputObservers) do
          GInputObservers[I].QueueImmediateOverlayRefresh;
      WM_MOUSEMOVE:
        // Left-button drags ONLY (Memo text selection, TrackBar / scrollbar
        // / grid drags): buttonless moves are pure hover traffic and stay
        // with the existing hover machinery - no re-capture needed.
        if (M.wParam and MK_LBUTTON) <> 0 then
          for I := 0 to High(GInputObservers) do
            GInputObservers[I].QueueImmediateOverlayRefresh;
    end;
  end;
  Result := CallNextHookEx(GInputHook, nCode, wParam, lParam);
end;

{==============================================================================
  GL function loading
==============================================================================}

procedure TFormParticleizer.LoadGLFunctions;

  function GetProc(const Name: AnsiString): Pointer;
  begin
    Result := wglGetProcAddress(PAnsiChar(Name));
    if (Result = nil) or (Result = Pointer(1)) or (Result = Pointer(2)) or (Result = Pointer(3)) or (Result = Pointer(-1)) then
      Result := GetProcAddress(GetModuleHandleA('opengl32.dll'), PAnsiChar(Name));
  end;

begin
  glCreateShader := GetProc('glCreateShader');
  glDeleteShader := GetProc('glDeleteShader');
  glShaderSource := GetProc('glShaderSource');
  glCompileShader := GetProc('glCompileShader');
  glGetShaderiv := GetProc('glGetShaderiv');
  glGetShaderInfoLog := GetProc('glGetShaderInfoLog');
  glCreateProgram := GetProc('glCreateProgram');
  glAttachShader := GetProc('glAttachShader');
  glLinkProgram := GetProc('glLinkProgram');
  glDeleteProgram := GetProc('glDeleteProgram');
  glGetProgramiv := GetProc('glGetProgramiv');
  glGetProgramInfoLog := GetProc('glGetProgramInfoLog');
  glUseProgram := GetProc('glUseProgram');
  glGetUniformLocation := GetProc('glGetUniformLocation');
  glUniform1f := GetProc('glUniform1f');
  glUniform2f := GetProc('glUniform2f');
  glUniform4f := GetProc('glUniform4f');
  glUniform1i := GetProc('glUniform1i');
  glUniform1ui := GetProc('glUniform1ui');
  // Array uniforms (uDespawnRects[8] / uDespawnFades[8]) need the *v forms.
  glUniform1fv := GetProc('glUniform1fv');
  glUniform4fv := GetProc('glUniform4fv');
  glDispatchCompute := GetProc('glDispatchCompute');
  glMemoryBarrier := GetProc('glMemoryBarrier');
  glGenBuffers := GetProc('glGenBuffers');
  glDeleteBuffers := GetProc('glDeleteBuffers');
  glBindBuffer := GetProc('glBindBuffer');
  glBufferData := GetProc('glBufferData');
  glBufferSubData := GetProc('glBufferSubData');
  glBindBufferBase := GetProc('glBindBufferBase');
  glMapBufferRange := GetProc('glMapBufferRange');
  glUnmapBuffer := GetProc('glUnmapBuffer');
  glGenTextures := GetProc('glGenTextures');
  glDeleteTextures := GetProc('glDeleteTextures');
  glBindTexture := GetProc('glBindTexture');
  glTexParameteri := GetProc('glTexParameteri');
  glTexStorage2D := GetProc('glTexStorage2D');
  glActiveTexture := GetProc('glActiveTexture');
  glBindImageTexture := GetProc('glBindImageTexture');
  glClearBufferData := GetProc('glClearBufferData');
  glGetTexImage := GetProc('glGetTexImage');
  // Liquid-glass post pass (DispatchBlitPass): attribute-less fullscreen
  // triangle into an FBO texture.
  glGenVertexArrays := GetProc('glGenVertexArrays');
  glDeleteVertexArrays := GetProc('glDeleteVertexArrays');
  glBindVertexArray := GetProc('glBindVertexArray');
  glGenFramebuffers := GetProc('glGenFramebuffers');
  glDeleteFramebuffers := GetProc('glDeleteFramebuffers');
  glBindFramebuffer := GetProc('glBindFramebuffer');
  glFramebufferTexture2D := GetProc('glFramebufferTexture2D');
  glCheckFramebufferStatus := GetProc('glCheckFramebufferStatus');
  glDrawArrays := GetProc('glDrawArrays');
  glViewport := GetProc('glViewport');

  if not Assigned(glDispatchCompute) or not Assigned(glBindImageTexture) then
    raise Exception.Create('OpenGL 4.3 compute shaders not supported');
  if not Assigned(glMapBufferRange) or not Assigned(glUnmapBuffer) then
    raise Exception.Create('OpenGL PBO (glMapBufferRange) not supported');
  if not Assigned(glActiveTexture) then
    raise Exception.Create('glActiveTexture not supported');
  if not Assigned(glUniform1ui) then
    raise Exception.Create('glUniform1ui not supported');
  if not Assigned(glUniform1fv) or not Assigned(glUniform4fv) then
    raise Exception.Create('glUniform*v (array uniforms for multi-despawn) not supported');
  if not Assigned(glClearBufferData) then
    raise Exception.Create('glClearBufferData not supported');
  if not Assigned(glGetTexImage) then
    raise Exception.Create('glGetTexImage not supported');
  // The post pass degrades gracefully: if any entry point is missing,
  // DispatchBlitPass keeps FPostReady = False and the readback falls back
  // to FOutputTex (the exact pre-glass pipeline). No hard failure here.
end;

function TFormParticleizer.CompileShader(AShaderType: Cardinal; const ASrc: AnsiString): Cardinal;
var
  SrcArr: PPAnsiChar;
  Len: Integer;
  Status: Integer;
  LogLen: Integer;
  Log: AnsiString;
begin
  Result := 0;
  if not Assigned(glCreateShader) then
    Exit;
  Result := glCreateShader(AShaderType);
  if Result = 0 then
    Exit;
  SrcArr := PPAnsiChar(@ASrc[1]);
  Len := Length(ASrc);
  glShaderSource(Result, 1, @SrcArr, @Len);
  glCompileShader(Result);
  glGetShaderiv(Result, GL_COMPILE_STATUS, @Status);
  if Status = 0 then
  begin
    glGetShaderiv(Result, GL_INFO_LOG_LENGTH, @LogLen);
    SetLength(Log, LogLen);
    if LogLen > 0 then
      glGetShaderInfoLog(Result, LogLen, nil, PAnsiChar(Log));
    glDeleteShader(Result);
    raise Exception.Create('Shader compile error: ' + string(Log));
  end;
end;

function TFormParticleizer.LinkProgram(const AShaders: array of Cardinal): Cardinal;
var
  I: Integer;
  Status: Integer;
  LogLen: Integer;
  Log: AnsiString;
begin
  Result := glCreateProgram;
  if Result = 0 then
    Exit;
  for I := Low(AShaders) to High(AShaders) do
    glAttachShader(Result, AShaders[I]);
  glLinkProgram(Result);
  glGetProgramiv(Result, GL_LINK_STATUS, @Status);
  if Status = 0 then
  begin
    glGetProgramiv(Result, GL_INFO_LOG_LENGTH, @LogLen);
    SetLength(Log, LogLen);
    if LogLen > 0 then
      glGetProgramInfoLog(Result, LogLen, nil, PAnsiChar(Log));
    glDeleteProgram(Result);
    raise Exception.Create('Program link error: ' + string(Log));
  end;
  for I := Low(AShaders) to High(AShaders) do
    glDeleteShader(AShaders[I]);
end;

{==============================================================================
  Shader sources

  Particle shader:
  - Lazy seeding is NOT used here (unlike the Liquid) because the CPU
    already fills the SSBO with random positions and colors when the mask
    is (re)built. The shader only has to integrate physics and write.
  - Ambient particles (flags == 0) drift with sine noise, wrap around
    the edges, and are pushed away from the mouse.
  - Bound particles (flags == 1) are pulled to homePos by a spring-damper
    and receive a tiny per-particle flutter so the button "breathes".
  - The mouse acts as a tangential + radial force field whose strength
    falls off exponentially with distance.
  - A hovered button makes ambient dust swirl tangentially around its
    edge (a soft halo) and adds a narrow white edge-glow band to the
    button's own bound particles. No center magnet, so the button face
    never saturates to white.
  - A click on the BACKGROUND pulses outward as an expanding ring
    shockwave (uClickPulse). A click on a BUTTON instead sets
    uBtnClickFlash (1.0 -> 0.0), which makes the button's edge particles
    flash bright briefly without disturbing the rest of the field.
  - Output is written into the image2D via imageLoad/imageStore.

  Decay shader:
  - Multiplies RGB by a per-frame trail factor, subtracts a small
    constant, and clamps the result at 0.85 so additive particle
    rendering can never fully white-out the background.
==============================================================================}
procedure TFormParticleizer.InitShaders;
const
  PARTICLE_SRC: AnsiString = '#version 430 core' + #10 + 'layout(local_size_x = 256) in;' + #10 + 'struct Particle {' + #10 + '  vec2 pos;' + #10 +
    '  vec2 vel;' + #10 + '  vec2 homePos;' + #10 + '  uint color;' + #10 + '  uint flags;' + #10 + '};' + #10 +
    'layout(binding = 0, std430) buffer ParticleSSBO {' + #10 + '  Particle Particles[];' + #10 + '};' + #10 +
    'layout(rgba8, binding = 0) uniform image2D uOutput;' + #10 + 'uniform float uDeltaTime;' + #10 + 'uniform float uTime;' + #10 +
    'uniform vec2  uResolution;' + #10 + 'uniform vec2  uMousePos;' + #10 +
    'uniform vec2  uMouseVel;' + #10 + 'uniform vec4  uHoverRect;' + #10 + 'uniform float uHoverGlow;' + #10 + 'uniform vec4  uFocusRect;' + #10 +
    'uniform float uFocusGlow;' + #10 + 'uniform float uClickPulse;' + #10 + 'uniform vec2  uClickPos;' + #10 + 'uniform uint  uParticleCount;' + #10 +
    'uniform uint  uAmbientCount;' + #10 + 'uniform float uBtnClickFlash;' + #10 +
    'uniform float uHoverRunnerGlow;' + #10 +
    // Multi-despawn: up to MAX_DESPAWN_SLOTS (= 8, keep in sync!) controls
    // can dissolve at the same time. A hidden TPanel makes every child
    // report invisible in the same overlay scan, so the whole subtree gets
    // one rect + fade each and vanishes as ONE shared smoke cloud.
    'uniform vec4  uDespawnRects[8];' + #10 + 'uniform float uDespawnFades[8];' + #10 + 'uniform int   uDespawnCount;' + #10 +
    'uniform float uSpringK;' + #10 + 'uniform float uMouseForce;' + #10 + 'uniform int   uBgMode;' + #10 + 'uniform int   uDespawnMode;' + #10 +
    'uniform int   uHoverMode;' + #10 +
    'uniform vec4  uCursorRect;' + #10 + 'uniform float uCursorBlink;' + #10 + 'uniform int   uUIStyle;' + #10 +
    // uRenderPass: flicker-free TWO-PASS render schedule. Pass 0 = full
    // physics + image writes for the gapless body (flags 1u) and the
    // ambient dust (flags 0u). Pass 1 = NO physics, image writes for the
    // text / edge particles (flags 2u) ONLY. Splitting body and text into
    // two barrier-separated dispatches removes the same-dispatch write
    // race that flickered 1 px along glyph edges (a body 2x2 splat could
    // still overwrite a just-written text pixel because its imageLoad read
    // stale data within one dispatch) and the bottom/right splat overhang.
    // pbeSnowMelt (uBgMode == 4) adds an OPTIONAL third pass (2): it runs
    // behind another image barrier after passes 0/1, which have by then
    // rendered every control into uOutput with alpha >= 0.9, so the snow /
    // meltwater layer can use the image as a pixel-accurate collision map.
    'uniform int   uRenderPass;' + #10 + #10 +
    'vec4 unpackCol(uint c){ return vec4(float((c>>16)&0xFF)/255.0, float((c>>8)&0xFF)/255.0, f' + 'loat(c&0xFF)/255.0, float((c>>24)&0xFF)/255.0); }' +
    #10 + #10 + 'void main(){' + #10 +
    // 1D dispatch: the CPU launches (uParticleCount + 255) / 256 work groups
    // on the X axis only, so the global invocation index is the particle
    // index directly.
    '  uint idx = gl_GlobalInvocationID.x;' + #10 +
    '  if (idx >= uParticleCount) return;' + #10 + '  vec2 pos = Particles[idx].pos;' + #10 + '  vec2 vel = Particles[idx].vel;' + #10 +
    '  vec2 home = Particles[idx].homePos;' + #10 + '  uint flags = Particles[idx].flags;' + #10 + #10 + '  float dt = clamp(uDeltaTime, 0.0, 0.033);' +
    #10 + #10 +
    // pbeNone (uBgMode == 3): background OFF. Ambient dust (flags == 0u) is
    // neither simulated nor drawn - main() returns immediately for every
    // background particle. Bound control particles (flags > 0u) are
    // unaffected and keep rendering razor sharp. Switching pbeNone on lets
    // the visible dust decay away via the TrailDecay pass (nothing redraws
    // it); switching back re-animates the frozen dust in place.
    '  if (flags == 0u && uBgMode == 3) return;' + #10 + #10 +
    // pbeSnowMelt (uBgMode == 4): passes 0/1 skip the ambient dust entirely
    // - it becomes the snow / meltwater layer, simulated and drawn
    // exclusively behind the third-pass barrier so it can never race the
    // control image being built.
    '  if (flags == 0u && uBgMode == 4 && uRenderPass < 2) return;' + #10 + #10 +
    // Ambient budget gate: the SSBO reserves its first uAmbientCount slots
    // for free-floating dust (the ACTIVE fraction of the ambient pool).
    // Particles with flags == 0 at or beyond that index are neither
    // simulated nor drawn: this covers the inactive tail of the dust pool
    // AND the inactive pixels inside control blocks (alpha <= 10 keeps
    // flags = 0, index >= ambient pool). Toggling AmbientDensity costs
    // zero CPU (no mask rebuild, no SSBO re-upload) - the uniform just
    // resizes the active dust subset in real time on the GPU.
    '  if (flags == 0u && idx >= uAmbientCount) return;'#10 + #10 +
    // Multi-despawn detection: a bound particle whose home falls inside ANY
    // active despawn rect belongs to a control being hidden / retired
    // (the overlay's Visible True->False edge - a whole TPanel subtree can
    // despawn AT THE
    // SAME TIME, hence up to 8 simultaneous rects). The particle loses its
    // spring, follows uDespawnMode and fades with ITS rect's fade
    // (alpha = despawnFade in the write section below).
    '  bool despawning = false;' + #10 + '  float despawnFade = 1.0;' + #10 + '  int despawnIdx = -1;' + #10 +
    '  if (uDespawnCount > 0 && flags > 0u) {' + #10 + '    for (int i = 0; i < 8; ++i) {' + #10 + '      if (i >= uDespawnCount) break;' + #10 +
    '      vec2 dpUV = uDespawnRects[i].xy / uResolution;' + #10 + '      vec2 dpSize = uDespawnRects[i].zw / uResolution;' + #10 +
    '      if (home.x >= dpUV.x && home.x <= dpUV.x + dpSize.x && home.y >= dpUV.y && home.y <=' + ' dpUV.y + dpSize.y) {' + #10 +
    '        despawning = true;' + #10 + '        despawnFade = uDespawnFades[i];' + #10 + '        despawnIdx = i;' + #10 + '        break;' + #10 +
    '      }' + #10 + '    }' + #10 + '  }' + #10 + #10 +
    // Physics: bound particles use a PURE spring-damper toward homePos
    // (uSpringK) - there is deliberately NO idle wobble. In the resting
    // state every control stands razor sharp with smooth edges and zero
    // holes; movement comes ONLY from mouse interaction (hover force below),
    // value/text morphing (in-place retarget via homePos) and spawn /
    // despawn effects. On despawn the particles lose their spring and follow
    // uDespawnMode (0 explode out, 1 dissolve up, 2 vortex suck, 3 instant,
    // 4 flow into ambient, 5 sink down). Ambient particles follow uBgMode
    // (0 flow field, 1 vortex, 2 embers, 3 off) and wrap around edges.
    // ALL PHYSICS runs in pass 0 only (spring-damper, despawn drift, dust
    // drift, mouse force, click shockwave, SSBO pos/vel writeback). Pass 1
    // skips it entirely: its pos comes straight from the SSBO, which pass 0
    // already integrated behind the inter-dispatch barrier - so no particle
    // is ever integrated twice per frame.
    '  if (uRenderPass == 0) {' + #10 + '  if (flags > 0u) {' + #10 + '    if (despawning) {' + #10 + '      vec2 dpUV = uDespawnRects[despawnIdx].xy / uResolution;' + #10 +
    '      vec2 dpSize = uDespawnRects[despawnIdx].zw / uResolution;' + #10 + '      vec2 dCenter = dpUV + dpSize * 0.5;' + #10 +
    '      vec2 fromC = home - dCenter;' + #10 + '      if (uDespawnMode == 0) {' + #10 + '        vel += normalize(fromC + vec2(1e-5)) * 0.5 * dt;' +
    #10 + '        vel *= 0.94;' + #10 + '      } else if (uDespawnMode == 1) {' + #10 + '        vel.y -= 0.4 * dt;' + #10 +
    '        vel += vec2(sin(uTime*4.0 + float(idx)*0.3), 0.0) * 0.05;' + #10 + '        vel *= 0.96;' + #10 + '      } else if (uDespawnMode == 2) {' +
    #10 + '        vec2 toC = normalize(-fromC + vec2(1e-5));' + #10 + '        vec2 tang = vec2(-toC.y, toC.x);' + #10 +
    '        vel += (toC * 0.3 + tang * 0.2) * dt;' + #10 + '        vel *= 0.93;' + #10 +
    '      } else if (uDespawnMode == 4) {' + #10 +
    // Flow into ambient: the dissolving control softens into the background
    // flow - a gentle sin/cos drift like the ambient dust, no burst, while
    // the per-rect fade (alpha -> 0) lets it melt away softly.
    '        vel += vec2(sin(uTime*0.8 + home.y*6.2832), cos(uTime*0.7 + home.x*5.0)) * 0.12 * dt;' + #10 +
    '        vel *= 0.97;' + #10 +
    '      } else if (uDespawnMode == 5) {' + #10 +
    // Sink down: the control sinks toward the bottom edge with a slight waver.
    '        vel.y += 0.35 * dt;' + #10 +
    '        vel += vec2(sin(uTime*3.0 + float(idx)*0.25), 0.0) * 0.04;' + #10 +
    '        vel *= 0.95;' + #10 +
    '      } else {' + #10 + '        vel *= 0.9;' + #10 +
    '      }' + #10 + '    } else {' + #10 + '      vec2 d = home - pos;' + #10 + '      float k = uSpringK;' + #10 + '      float c = 18.0;' + #10 +
    '      vel += d * k * dt - vel * c * dt;' + #10 + '    }' + #10 + '  } else {' + #10 +
    '    if (uBgMode == 0) {' + #10 + '      vel += vec2(sin(uTime*0.6 + float(idx)*0.07), cos(uTime*0.5 + float(idx)*0.05)) * 0.' + '0015;' + #10 +
    '    } else if (uBgMode == 1) {' + #10 + '      vec2 toC = vec2(0.5) - pos;' + #10 + '      float dc = length(toC) + 1e-5;' + #10 +
    '      vel += vec2(-toC.y, toC.x) / dc * 0.0012;' + #10 + '      vel += toC / dc * 0.0003;' + #10 + '    } else if (uBgMode == 2) {' + #10 +
    '      vel.y -= 0.002;' + #10 + '      vel += vec2(sin(uTime*1.5 + float(idx)*0.2), 0.0) * 0.0008;' + #10 + '    } else {' + #10 +
    '      vel += vec2(sin(uTime*0.3 + float(idx)*0.05), cos(uTime*0.25 + float(idx)*0.04)) * 0' + '.0003;' + #10 + '    }' + #10 +
    '    vel *= 0.985;' + #10 + '    if (pos.x < -0.02) pos.x += 1.04;' + #10 + '    if (pos.x >  1.02) pos.x -= 1.04;' + #10 +
    '    if (pos.y < -0.02) pos.y += 1.04;' + #10 + '    if (pos.y >  1.02) pos.y -= 1.04;' + #10 + '  }' + #10 + #10 +
    // Mouse force (uHoverMode selects the interaction style): applies to
    // AMBIENT DUST ONLY (flags == 0u). Bound control particles (flags > 0u)
    // NEVER receive a positional hover force - displacing them opened black
    // holes / cracks whenever the splat could not cover the vacated pixels.
    // The cursor interaction for the CONTROLS is the liquid-glass post pass
    // (DispatchBlitPass): a continuous UV refraction of the final image
    // around the cursor, which cannot tear anything apart. The dust keeps
    // the classic fluid physics, ONLY inside a HARD 50 PIXEL radius around
    // the cursor. The distance is measured in REAL pixels
    // (diffPx = (pos - (uMousePos / uResolution)) * uResolution), not in UV,
    // so the effect can never reach across the screen: outside the 50 px
    // radius vel is left completely untouched (exactly 0.0 force - zero
    // influence on position and velocity). Inside the radius the force
    // falls off softly with (1.0 - distPx / 50.0), i.e. zero exactly at the
    // rim (no visible cutoff seam). Modes: 0 = repel wave (fluid push +
    // gentle swirl - the classic water-like behaviour), 1 = magnet pull
    // (soft attraction), 2 = vortex swirl (strong local orbit, almost no
    // radial push), 3 = glow only and 4 = liquid warp (NO positional force
    // - the cursor glow below / the liquid-warp refraction of the post pass
    // is the whole effect).
    '  vec2 mUV = uMousePos / uResolution;' + #10 + '  if (flags == 0u && mUV.x >= 0.0 && mUV.x <= 1.0 && mUV.y >= 0.0 && mUV.y <= 1.0) {' + #10 +
    '    vec2 diffPx = (pos - (uMousePos / uResolution)) * uResolution;' + #10 + '    float distPx = length(diffPx);' + #10 +
    '    if (distPx < 280.0) {' + #10 +
    '      vec2 d = pos - mUV;' + #10 + '      float dist = length(d) + 1e-5;' + #10 +
    '      float infl = (1.0 - distPx / 180.0);' + #10 +

    '      if (uHoverMode == 2) {' + #10 +
    '        vel += vec2(-d.y, d.x) / dist * uMouseForce * infl * 1.8;' + #10 +
    '        vel += -d / dist * uMouseForce * infl * 0.85;' + #10 +
    '      } else {' + #10 +
    '        vel += -d / dist * uMouseForce * infl * 1.2;' + #10 +
    '      }' + #10 +



    '    }' + #10 +
    '  }' + #10 + #10 +
    '  if (uClickPulse > 0.001 && flags == 0u) {' + #10 + '    vec2 cUV = uClickPos / uResolution;' + #10 + '    vec2 d = pos - cUV;' + #10 +
    '    float dist = length(d) + 1e-5;' + #10 + '    float ringRadius = uClickPulse * 0.5;' + #10 + '    float ringThickness = 0.08;' + #10 +
    '    float distToRing = abs(dist - ringRadius);' + #10 + '    float ring = exp(-distToRing * distToRing / (2.0 * ringThickness * ringThickness));' +
    #10 + '    vel += d / dist * ring * uClickPulse * 1.2;' + #10 + '  }' + #10 + #10 + '  pos += vel * dt;' + #10 + '  Particles[idx].pos = pos;' +
    #10 + '  Particles[idx].vel = vel;' + #10 + '  }' + #10 +
    '  vec2 mUV = uMousePos / uResolution;' + #10 + #10 +
    // pbeSnowMelt third pass: snow settling on the hot controls and
    // meltwater flowing down their sides. Dispatched only for uBgMode == 4,
    // behind the barrier that follows passes 0/1 - every control pixel then
    // sits in uOutput with alpha >= 0.9, so the image doubles as a
    // pixel-accurate collision map. Ambient dust (flags == 0u) carries its
    // state in vel.y = heat (0.0 fresh snow, >= 1.0 melted water drop);
    // vel.x stays untouched, so leaving the mode restores the old dust
    // drift seamlessly.
    '  if (uRenderPass == 2) {' + #10 +
    '    if (uBgMode == 4 && flags == 0u) {' + #10 +
    '      float heat = clamp(vel.y, 0.0, 2.0);' + #10 +
    '      ivec2 res = ivec2(uResolution);' + #10 +
    '      ivec2 px = clamp(ivec2(pos * uResolution), ivec2(0), res - 1);' + #10 +
    '      bool belowSolid = (px.y + 1 < res.y) &&' + #10 +
    '        (imageLoad(uOutput, px + ivec2(0, 1)).a >= 0.85);' + #10 +
    // Hot surface: the cursor sits within 80 px of the flake, or the
    // surface pixel it rests on belongs to the hovered control (uHoverRect
    // is -1 while nothing is hovered).
    '      bool hot = length((pos - mUV) * uResolution) < 80.0;' + #10 +
    '      vec2 bp = vec2(px + ivec2(0, 1)) + vec2(0.5);' + #10 +
    '      if (belowSolid && uHoverRect.x >= 0.0 &&' + #10 +
    '          bp.x >= uHoverRect.x && bp.x <= uHoverRect.x + uHoverRect.z &&' + #10 +
    '          bp.y >= uHoverRect.y && bp.y <= uHoverRect.y + uHoverRect.w) hot = true;' + #10 +
    '      if (heat < 1.0) {' + #10 +
    '        if (belowSolid) {' + #10 +
    // Settled on a control top edge: stop the downward motion and heat up.
    // A hot control melts its snow 4x faster.
    '          heat += dt * (hot ? 1.0 : 0.25);' + #10 +
    '        } else {' + #10 +
    // Falling: gentle wind sway. vel.y stores heat, so the fall speed is
    // integrated straight into the position.
    '          pos.x += sin(uTime * 2.2 + float(idx) * 0.37) * 16.0 * dt / uResolution.x;' + #10 +
    '          float rndSpd = fract(sin(float(idx) * 12.9898) * 43758.5453);' + #10 +
    '          pos.y += (25.0 + 95.0 * rndSpd) * dt / uResolution.y;' + #10 +

    '        }' + #10 +
    '      } else {' + #10 +
    '        if (belowSolid) {' + #10 +
    // Melted water drop: while a control pixel remains below, slide
    // sideways along the top edge (deterministic idx parity, overridden
    // toward open space) until it clears the side edge and drips freely.
    '          bool leftOpen = (px.x > 0) && (imageLoad(uOutput, px + ivec2(-1, 0)).a < 0.85);' + #10 +
    '          bool rightOpen = (px.x + 1 < res.x) && (imageLoad(uOutput, px + ivec2(1, 0)).a < 0.85);' + #10 +
    '          float dir = (idx % 2u == 0u) ? -1.0 : 1.0;' + #10 +
    '          if (dir < 0.0 && !leftOpen && rightOpen) dir = 1.0;' + #10 +
    '          if (dir > 0.0 && !rightOpen && leftOpen) dir = -1.0;' + #10 +
    '          pos.x += dir * 90.0 * dt / uResolution.x;' + #10 +
    '        } else {' + #10 +
    '          pos.y += 170.0 * dt / uResolution.y;' + #10 +
    '        }' + #10 +
    '      }' + #10 +
    '      if (pos.x < -0.02) pos.x += 1.04;' + #10 +
    '      if (pos.x >  1.02) pos.x -= 1.04;' + #10 +
    // Top respawn: past the bottom edge, restart as fresh snow.
    '      if (pos.y > 1.01) { pos.y = -0.01; heat = 0.0; }' + #10 +
    '      Particles[idx].pos = pos;' + #10 +
    '      Particles[idx].vel = vec2(vel.x, heat);' + #10 +
    // Clean compositing: snow and water draw only onto empty background
    // pixels, so controls and text are never overwritten.
    '      px = clamp(ivec2(pos * uResolution), ivec2(0), res - 1);' + #10 +
    '      vec4 under = imageLoad(uOutput, px);' + #10 +
    '      if (under.a < 0.85) {' + #10 +
    '        vec3 sc = (heat >= 1.0) ? vec3(0.25, 0.72, 1.0)' + #10 +
    '          : mix(vec3(0.95, 0.98, 1.0), vec3(0.62, 0.84, 1.0), clamp(heat, 0.0, 1.0) * 0.4);' + #10 +
    '        imageStore(uOutput, px, vec4(sc, 1.0));' + #10 +
    '      }' + #10 +
    '    }' + #10 +
    '    return;' + #10 +
    '  }' + #10 + #10 +
    // Write. Bound particles (flags > 0u) overwrite their pixel directly
    // via imageStore - NO imageLoad, so dense buttons avoid the
    // Read-Modify-Write cache stall. Only ambient dust (flags == 0u) reads
    // the existing pixel and adds softly. Ambient alpha 0.14 keeps the
    // visual delta between a low AmbientDensity (little dust) and a high
    // one (much dust) immediate and crystal clear when "Toggle Dust" is
    // clicked.
    '    vec2 drawPos = pos;' + #10 +
    '    if (uHoverMode == 4 && mUV.x >= 0.0 && mUV.x <= 1.0 && mUV.y >= 0.0 && mUV.y <= 1.0 && uHoverGlow > 0.001) {' + #10 +
    '      vec2 dPx = (pos - mUV) * uResolution;' + #10 +
    '      float rPx = length(dPx);' + #10 +
    '      if (rPx < 165.0 && rPx > 0.001) {' + #10 +
    '        float w = smoothstep(165.0, 0.0, rPx) * clamp(uHoverGlow, 0.0, 1.0);' + #10 +
    '        float w2 = w * w;' + #10 +
    '        vec2 dir = dPx / rPx;' + #10 +
    '        vec2 tang = vec2(-dir.y, dir.x);' + #10 +
    '        float ang = atan(dPx.y, dPx.x);' + #10 +
    '        float turb = sin(ang * 3.0 + uTime * 2.4 + rPx * 0.04) * cos(ang * 2.0 - uTime * 1.9);' + #10 +
    '        float pRnd = fract(sin(float(idx) * 12.9898) * 43758.5453) * 2.0 - 1.0;' + #10 +
    '        float pRnd2 = fract(sin(float(idx) * 78.233) * 29413.173) * 2.0 - 1.0;' + #10 +
    '        float wave = sin(rPx * 0.14 - uTime * 5.2 + turb * 2.2) * 9.0 * w2;' + #10 +
    '        float swirl = (sin(rPx * 0.06 + uTime * 2.7 + turb * 1.8) * 12.0 + turb * 8.0) * w2;' + #10 +
    '        vec2 jitter = vec2(pRnd, pRnd2) * (3.5 * w2 * w);' + #10 +
    '        drawPos += (dir * (wave + rPx * 0.14 * w2) + tang * swirl + jitter) / uResolution;' + #10 +
    '      }' + #10 +
    '    }' + #10 +
    '    ivec2 px = ivec2(drawPos * uResolution);' + #10 +
 '  if (px.x >= 0 && px.x < int(uResolution.x) && px.y >= 0 && px.y < int(uResolution.y)) {' + #10 +
    '    vec4 col = unpackCol(Particles[idx].color);' + #10 + '    float alpha;' + #10 + '    if (flags == 0u) alpha = 0.14;' + #10 +
    '    else if (despawning) alpha = despawnFade;' + #10 + '    else if (flags == 2u) alpha = 1.0;' + #10 + '    else alpha = 0.92;' + #10 +
    '    col.a = alpha;' + #10 +
    // Cursor flashlight: a soft light halo traveling with the mouse. Every
    // particle (button body, text, PNG, ambient dust) within a small radius
    // gently brightens; as the cursor moves on, the particle leaves the radius
    // and the TrailDecay pass fades its glow softly back (ambient dust leaves a
    // gentle glowing trail; bound particles light up crisply under the cursor).
    // uHoverGlow (the "Hover Glow" slider) drives brightness / radius.
    // smoothstep(0.065, 0.0, mDist) = full at the cursor, smoothly 0 at the rim
    // - a soft outward falloff with zero derivative at both ends, so it never
    // reads as a hard bright disc, only as a diffuse flashlight pool.
    // Cursor flashlight / hover colour (soft-faded in time AND space). The
    // uHoverGlow uniform carries FCurrentHoverGlow - the CPU-side field that
    // eases toward FHoverGlowStrength while the cursor is inside the form and
    // toward 0.0 on leave, COMPLETELY independent of what sits under the
    // cursor (no snap-on at control edges). The effect applies to EVERY
    // particle - ambient dust (flags == 0u) AND all bound controls
    // (flags > 0u) - inside a 240 px radius around the cursor with a smooth
    // Hermite ease: f = smoothstep(240.0, 0.0, distPx),
    // ease = f * f * (3.0 - 2.0 * f) (full at the cursor, 0 at the rim, zero
    // derivative at both ends). The per-mode blend strengths scale with
    // glowAmt = ease * uHoverGlow, so the temporal fade and the spatial ease
    // combine smoothly - a mode colour crosses a whole control boundary
    // without popping and covers several neighbouring controls at once as
    // the cursor sweeps across them. Ambient dust receives the SAME smooth
    // cyan / blue magnetic glow in every hover mode (0-4); the per-mode
    // colours below act on bound UI controls only.
    '    if (mUV.x >= 0.0 && mUV.x <= 1.0 && mUV.y >= 0.0 && mUV.y <= 1.0 && uHoverGlow > 0.001) {' + #10 +
    '      vec2 diffPx = (pos - mUV) * uResolution;' + #10 +
    '      float distPx = length(diffPx);' + #10 +
    '      if (distPx < 240.0) {' + #10 +
    '        float f = smoothstep(240.0, 0.0, distPx);' + #10 +
    '        float ease = f * f * (3.0 - 2.0 * f);' + #10 +
    '        float glowAmt = ease * clamp(uHoverGlow, 0.0, 0.45);' + #10 +

    '        if (flags == 0u) {' + #10 +
    '          // Ambient dust reacts with the SAME smooth cyan / blue magnetic' + #10 +
    '          // glow in EVERY hover mode (0-4): the background always carries' + #10 +
    '          // the same rich luminous aura regardless of the selected hover' + #10 +
    '          // style. The per-mode styles below act on UI controls only.' + #10 +
    '          col.rgb = mix(col.rgb, vec3(0.15, 0.85, 1.0), glowAmt * 0.85);' + #10 +
    '        } else if (uHoverMode == 1) {' + #10 +
    '          col.rgb = mix(col.rgb, col.rgb * vec3(0.88, 0.96, 1.0) + vec3(0.0, 0.08, 0.14), glowAmt * 0.65);' + #10 +
    '        } else if (uHoverMode == 2) {' + #10 +

    '          // Mode 2 (controls): rotating prismatic rainbow vortex' + #10 +
    '          float ang = atan(diffPx.y, diffPx.x) + uTime * 4.5 - distPx * 0.04;' + #10 +
    '          vec3 rainbow = 0.5 + 0.5 * cos(ang + vec3(0.0, 2.09, 4.18));' + #10 +
    '          col.rgb = mix(col.rgb, col.rgb * 0.45 + rainbow * 0.75, glowAmt * 0.8);' + #10 +
    '        } else if (uHoverMode == 3) {' + #10 +
    '          // Mode 3 (controls): cyber-gold / heatmap scanner' + #10 +
    '          float lum = dot(col.rgb, vec3(0.299, 0.587, 0.114));' + #10 +
    '          vec3 heat = mix(vec3(0.05, 0.35, 0.95), vec3(1.0, 0.55, 0.05), 1.0 - lum);' + #10 +
    '          col.rgb = mix(col.rgb, heat, glowAmt * 0.85);' + #10 +
    '        } else if (uHoverMode == 4) {' + #10 +
    '          // Mode 4 (controls): wet glass shimmer - a cool cyan tint that' + #10 +
    '          // feeds the liquid-warp refraction of the post pass.' + #10 +
    '          col.rgb = mix(col.rgb, col.rgb * vec3(0.86, 0.97, 1.08) + vec3(0.0, 0.07, 0.12), glowAmt * 0.6);' + #10 +
    '        } else {' + #10 +
    '          // Mode 0 (controls): animated cyan/violet energy wave + edge glow' + #10 +
    '          float pulse = 0.5 + 0.5 * sin(distPx * 0.22 - uTime * 7.0);' + #10 +
    '          vec3 waveCol = mix(vec3(0.0, 0.85, 1.0), vec3(0.75, 0.2, 1.0), pulse);' + #10 +
    '          col.rgb = mix(col.rgb, col.rgb * waveCol + waveCol * 0.38, glowAmt * 0.85);' + #10 +
    '        }' + #10 +
    '      }' + #10 +
    '    }' + #10 +

    // Focus rim glow: a steady soft rim on the focused pctEdit's bound
    // particles (uFocusRect). Same rounded-box SDF edge technique as the LED
    // runner but WITHOUT the orbiting spot - a calm frame that stays lit while
    // the edit is focused, signalling "you are typing here". Subtle
    // (uFocusGlow ~ 0.5 * uHoverGlow, then * 0.6 here) so it never competes
    // with the caret.
    '    if (uFocusRect.x >= 0.0 && flags > 0u && !despawning && uFocusGlow > 0.001) {' + #10 + '      vec2 fUV = uFocusRect.xy / uResolution;' + #10 +
    '      vec2 fSize = uFocusRect.zw / uResolution;' + #10 + '      vec2 fMin = fUV;' + #10 + '      vec2 fMax = fUV + fSize;' + #10 +
    '      if (home.x >= fMin.x && home.x <= fMax.x && home.y >= fMin.y && home.y <= fMax.y) {' + #10 +
    '        vec2 fp = home - (fUV + fSize * 0.5);' + #10 + '        vec2 fh = fSize * 0.5;' + #10 +
    '        float fr = min(fSize.x, fSize.y) * 0.25;' + #10 + '        vec2 fq = abs(fp) - (fh - fr);' + #10 +
    '        float fsd = length(max(fq, 0.0)) + min(max(fq.x, fq.y), 0.0) - fr;' + #10 +
    '        float fedgeDist = -fsd / max(min(fSize.x, fSize.y), 1e-5);' + #10 + '        float fedgeGlow = exp(-fedgeDist * fedgeDist * 220.0);' +
    #10 + '        col.rgb += vec3(fedgeGlow) * uFocusGlow * 0.6;' + #10 + '      }' + #10 + '    }' + #10 +
    // LED-strip rim runner - now on HOVER and on CLICK. uHoverRunnerGlow is
    // a soft 0 -> 1 envelope the CPU fades while the cursor hovers a large
    // rectangular control (Bounds >= 55 x 22 px: TButton, TMemo, TStringGrid,
    // TTreeView, TComboBox, TImage, TProgressBar, TTrackBar, ... - small
    // TCheckBox / TRadioButton / TLabel are skipped). While
    // uHoverRunnerGlow > 0.01 the bright light point travels CONTINUOUSLY
    // around the rounded rim with atan(hp.y, hp.x) - uTime * 2.6. The click
    // flash (uBtnClickFlash) keeps its original one-revolution orbit and
    // BOOSTS the rim light on top while it decays. Both terms ride the
    // rounded-box SDF edgeGlow so they hug the contour, and their sum is
    // scaled by the soft-faded uHoverGlow, so the whole rim light fades in
    // and out smoothly with the cursor.
    '    if (uHoverRect.x >= 0.0 && flags > 0u && !despawning && (uBtnClickFlash > 0.01 || uHoverRunnerGlow > 0.01)) {' + #10 + '      vec2 hUV = uHoverRect.xy / uResolution;' +
    #10 + '      vec2 hSize = uHoverRect.zw / uResolution;' + #10 + '      vec2 hMin = hUV;' + #10 + '      vec2 hMax = hUV + hSize;' + #10 +
    '      if (home.x >= hMin.x && home.x <= hMax.x && home.y >= hMin.y && home.y <= hMax.y) {' + #10 +
    '        vec2 hp = home - (hUV + hSize * 0.5);' + #10 + '        vec2 hh = hSize * 0.5;' + #10 + '        float r = min(hSize.x, hSize.y) * 0.25;' +
    #10 + '        vec2 q = abs(hp) - (hh - r);' + #10 + '        float sd = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;' + #10 +
    '        float edgeDist = -sd / max(min(hSize.x, hSize.y), 1e-5);' + #10 + '        float edgeGlow = exp(-edgeDist * edgeDist * 180.0);' + #10 +
    '        float ang = atan(hp.y, hp.x);' + #10 + '        float runner = 0.0;' + #10 +
    '        if (uHoverRunnerGlow > 0.01) runner += pow(max(0.0, cos(ang - uTime * 2.6)), 12.0) * uHoverRunnerGlow;' + #10 +
    '        if (uBtnClickFlash > 0.01) runner += pow(max(0.0, cos(ang - (1.0 - uBtnClickFlash) * 6.28318)), 12.0) * uBtnClickFlash;' + #10 +
    '        col.rgb += vec3(0.35, 0.85, 1.0) * runner * edgeGlow * uHoverGlow * 0.42;' + #10 +
 '      }' + #10 + '    }' + #10 +
    // === UI STYLE (bound, non-despawning particles only) ===
    // pusHolographic (1): sci-fi hologram - only every 2nd bound particle
    // renders (sparse), as a crisp 1x1 dot, modulated by a horizontal scanline
    // wave and tinted with a cool cyan/neon shimmer.
    // pusSolidFluid (0): unchanged - falls through to the flags-based write.
    '    if (flags > 0u && !despawning) {' + #10 + '      if (uUIStyle == 1) {' + #10 + '        if ((idx % 2u) != 0u) return;' + #10 +
    '        col.rgb *= (0.75 + 0.25 * sin(pos.y * uResolution.y * 1.4 + uTime * 5.0));' + #10 +
    '        col.rgb = col.rgb * 1.25 + vec3(0.0, 0.14, 0.24);' + #10 + '        col.a = 1.0;' + #10 + '      }' + #10 + '    }' + #10 +
    // Cursor caret glow (pctEdit): a soft glow on bound particles whose home is
    // in uCursorRect (a thin vertical strip just past the focused edit's text),
    // modulated by uCursorBlink (smooth 0..1 envelope, 0.5 s blink). Drawn in
    // the shader so the caret blinks WITHOUT ever re-rendering / re-uploading
    // the edit slot - the mouse-deformation of the edit stays untouched
    // by the blink.
    '    if (uCursorRect.x >= 0.0 && flags > 0u && !despawning && uCursorBlink > 0.001) {' + #10 + '      vec2 crUV = uCursorRect.xy / uResolution;' +
    #10 + '      vec2 crSize = uCursorRect.zw / uResolution;' + #10 +
    '      if (home.x >= crUV.x && home.x <= crUV.x + crSize.x && home.y >= crUV.y && home.y <=' + ' crUV.y + crSize.y) {' + #10 +
    '        col.rgb += vec3(uCursorBlink) * 1.4;' + #10 + '        col.a = 1.0;' + #10 + '      }' + #10 + '    }' + #10 +
    // TWO-PASS WRITE (flicker-free layering): pass 0 writes the gapless
    // BODY layer (flags 1u, direct 2x2 splat - nothing else writes this
    // layer in pass 0) plus the ambient dust; the inter-dispatch memory
    // barrier then lets pass 1 rewrite EVERY text / edge pixel (flags 2u)
    // unconditionally on top, so a body splat can never overwrite a
    // just-written glyph pixel. Text is always the final value of its
    // pixel: no race, no blur, no flicker. Despawning body pixels splat
    // with their fade alpha in
    // pass 0; despawning text pixels fade out in pass 1 (their drift was
    // integrated in pass 0). Styled writes (pusHolographic) render as a
    // single crisp 1x1 dot instead of the 2x2 body splat.
    '    bool styled = (uUIStyle == 1) && flags > 0u && !despawning;' + #10 +
    '    if (uRenderPass == 0) {' + #10 +
    '      if (flags == 1u) {' + #10 + '        imageStore(uOutput, px, col);' + #10 +
    '        if (!styled) {' + #10 +
    '          if (px.x + 1 < int(uResolution.x)) imageStore(uOutput, px + ivec2(1, 0), col);' + #10 +
    '          if (px.y + 1 < int(uResolution.y)) imageStore(uOutput, px + ivec2(0, 1), col);' + #10 +
    '          if (px.x + 1 < int(uResolution.x) && px.y + 1 < int(uResolution.y)) imageStore(uOutput, px + ivec2(1, 1), col);' + #10 +
    '        }' + #10 +
    '      } else if (flags == 0u) {' + #10 +
    // Ambient layering: only write where no control pixel already sits.
    // Control pixels (text at 1.0, body at 0.92 decayed to ~0.86) block ambient
    // writes (existing.a >= 0.5) so the background stays cleanly BEHIND UI.
    '        vec4 existing = imageLoad(uOutput, px);' + #10 + '        if (existing.a < 0.5) {' + #10 +
    '          vec4 outc = clamp(existing + col * alpha, vec4(0.0), vec4(1.0));' + #10 + '          outc.a = max(existing.a, alpha);' + #10 +
    '          imageStore(uOutput, px, outc);' + #10 + '        }' + #10 +
    '      }' + #10 + '    } else {' + #10 +
    // PASS 1: text / edge pixels only - unconditional 1x1 imageStore AFTER
    // the body dispatch, always the final value of the pixel.
    '      if (flags == 2u) imageStore(uOutput, px, col);' + #10 + '    }' + #10 + '  }' + #10 + '}';
  DECAY_SRC: AnsiString = '#version 430 core' + #10 +
    'layout(local_size_x = 16, local_size_y = 16) in;' + #10 +
    'layout(rgba8, binding = 0) uniform image2D uOutput;' + #10 +
    'uniform vec2 uResolution;' + #10 +
    'uniform float uDecayFactor;' + #10 +
    'void main(){' + #10 +
    '  ivec2 px = ivec2(gl_GlobalInvocationID.xy);' + #10 +
    '  if (px.x >= int(uResolution.x) || px.y >= int(uResolution.y)) return;' + #10 +
    '  vec4 c = imageLoad(uOutput, px);' + #10 +
    '  if (c.a > 0.92) {' + #10 +
    '    // Clear the previous frame control pixels cleanly: no smearing, no flicker' + #10 +
    '    imageStore(uOutput, px, vec4(0.0));' + #10 +
    '  } else {' + #10 +
    '    c.rgb *= uDecayFactor;' + #10 +
    '    c.a   *= uDecayFactor;' + #10 +
    '    imageStore(uOutput, px, c);' + #10 +
    '  }' + #10 +
    '}';

  // Liquid-glass post pass (the final SCREEN shader). A vertex-only
  // fullscreen triangle (no attributes, positions derived from
  // gl_VertexID) covers the target once, with vUV spanning [0,1] across
  // the viewport so sampling coordinates stay aligned with the final
  // screen positions; the fragment shader below refracts the finished
  // uOutput image around the cursor.
  BLIT_VERT_SRC: AnsiString = '#version 430 core' + #10 +
    'out vec2 vUV;' + #10 +
    'void main(){' + #10 +
    '  vec2 p = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2));' + #10 +
    '  // Fullscreen triangle over vUV [0,1]: p = (ndc + 1) / 2, so vUV' + #10 +
    '  // spans the whole texture across the viewport and vUV.y equals the' + #10 +
    '  // from-top fraction of the final image (screen/texture Y alignment).' + #10 +
    '  vUV = p;' + #10 +
    '  gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);' + #10 +
    '}';

  // The glass, MODE-SPECIFIC and clearly visible on every stage: inside a
  // 110 px radius around uMousePos (140 px for the liquid-warp mode) with
  // a smoothstep falloff that is EXACTLY zero at the rim (far controls
  // stay untouched). Because the warp acts on the SAMPLED UVs - texture()
  // reads between pixels - the UI below the cursor bends fluidly like real
  // glass / water while every control particle stays exactly on its home
  // pixel: no black holes, no cracks, on any theme, with razor-sharp text.
  // Screen/texture Y alignment: the texture rows run top-first (row 0 =
  // screen top) and the fullscreen triangle makes vUV.y equal the from-top
  // fraction of the final image, so the mouse position needs no flip and
  // the lens centers exactly on the cursor.
  //   uHoverMode 0 (pheRepelWave): LIQUID GLASS - strong lens refraction
  //     (UV pull up to ~20 px at mid radius), animated water rings
  //     sin(distPx * 0.25 - uTime * 7.0), 3-5 px chromatic aberration and
  //     a glossy cyan/white light rim plus a white catch-light glint.
  //   uHoverMode 1 (magnet): GRAVITATIONAL LENS - the image contracts
  //     toward the cursor (peak ~25 px) and glows in pulsing neon
  //     cyan/magenta.
  //   uHoverMode 2 (vortex): LIQUID VORTEX - the UVs rotate softly around
  //     the cursor (rot2, angle scaled by the falloff), each RGB channel
  //     with a slightly different angle (prismatic split) plus a flowing
  //     hue shift driven by uTime.
  //   uHoverMode 3 (glow only): HOLOGRAM - no UV distortion at all, just a
  //     rich pulsating colour / brightness aura around the cursor.
  //   uHoverMode 4 (pheLiquidWarp): LIQUID WARP - the pure water-lens
  //     refraction mode: a smooth continuous lens pull + gentle ripple +
  //     slow swirl over a wide smoothstep(140.0, 0.0, distPx) * uHoverGlow
  //     falloff, subtle chromatic aberration and a cool glass rim. Warping
  //     the SAMPLED UVs cannot open black gaps: every sample stays a real
  //     edge-clamped texture fetch and the alpha comes from the texel.
  BLIT_FRAG_SRC: AnsiString = '#version 430 core' + #10 +
    'in vec2 vUV;' + #10 +
    'layout(location = 0) out vec4 FragColor;' + #10 +
    'uniform sampler2D uTex;' + #10 +
    'uniform vec2  uResolution;' + #10 +
    'uniform vec2  uMousePos;' + #10 +
    'uniform float uTime;' + #10 +
    'uniform float uHoverGlow;' + #10 +
    'uniform int   uHoverMode;' + #10 +
    // Rodrigues hue rotation around the grey axis: h = 0 leaves c untouched.
    'vec3 hueShift(vec3 c, float h){' + #10 +
    '  const vec3 k = vec3(0.57735);' + #10 +
    '  float ca = cos(h);' + #10 +
    '  return c * ca + cross(k, c) * sin(h) + k * dot(k, c) * (1.0 - ca);' + #10 +
    '}' + #10 +
    'vec2 rot2(vec2 v, float a){ float c = cos(a); float s = sin(a); return vec2(c * v.x - s * v.y, s * v.x + c * v.y); }' + #10 +
    'void main(){' + #10 +
    '  vec2 uv = vUV;' + #10 +
    '  // Screen/texture aligned Y: the texture rows run top-first (row 0 =' + #10 +
    '  // screen top) and vUV.y above equals the from-top fraction of the' + #10 +
    '  // final image, so the mouse needs NO flip - the refraction lens' + #10 +
    '  // centers exactly on the cursor in every mode.' + #10 +
    '  vec2 mTex = vec2(uMousePos.x / uResolution.x, 1.0 - uMousePos.y / uResolution.y);' + #10 +

    '  bool mouseOn = (mTex.x >= 0.0) && (mTex.x <= 1.0) && (mTex.y >= 0.0) && (mTex.y <= 1.0);' + #10 +
    '  if (!mouseOn) { FragColor = texture(uTex, uv); return; }' + #10 +
    '  vec2 diffPx = (uv - mTex) * uResolution;' + #10 +
    '  float distPx = length(diffPx);' + #10 +
    '  float R = 110.0;' + #10 +
    '  float infl = smoothstep(R, 0.0, distPx);' + #10 +
    '  float infl2 = infl * infl;' + #10 +
    '  vec2 dir = (distPx > 1e-4) ? diffPx / distPx : vec2(0.0);' + #10 +
    '  vec2 tang = vec2(-dir.y, dir.x);' + #10 +
    // Per-channel warp (R/G/B sampled at slightly different UVs) + the
    // additive glow colour / amount, both selected per uHoverMode below.
    '  vec2 warpR = vec2(0.0);' + #10 +
    '  vec2 warpG = vec2(0.0);' + #10 +
    '  vec2 warpB = vec2(0.0);' + #10 +
    '  vec3 glowCol = vec3(0.0);' + #10 +
    '  float glowAmt = 0.0;' + #10 +
    '  float hue = 0.0;' + #10 +
    '  if (uHoverMode == 0) {' + #10 +
    // LIQUID GLASS: lens pull peaks ~20 px at mid radius (0.75 * 55 * 0.5),
    // animated water rings, subtle liquid swirl, 3-5 px chromatic
    // aberration, cyan/white glossy rim band.
    '    float lens   = -0.75 * infl * distPx;' + #10 +
    '    float ripple = 3.0 * infl2 * sin(distPx * 0.25 - uTime * 7.0);' + #10 +
    '    float swirl  = 1.1 * infl2 * sin(distPx * 0.09 + uTime * 3.5);' + #10 +
    '    vec2 w = dir * (lens + ripple) + tang * swirl;' + #10 +
    '    warpG = w;' + #10 +
    '    warpR = w + dir * (4.5 * infl);' + #10 +
    '    warpB = w - dir * (4.5 * infl);' + #10 +
    '    float band = exp(-pow((distPx - R * 0.72) / (R * 0.15), 2.0));' + #10 +
    '    glowCol = vec3(0.55, 1.0, 1.0);' + #10 +
    '    glowAmt = band * infl * 1.4;' + #10 +
    '  } else if (uHoverMode == 1) {' + #10 +
    // MAGNET / GRAVITATIONAL LENS: strong inward contraction + pulsing
    // neon cyan <-> magenta energy glow.
    '    vec2 w = dir * (-0.9 * infl * distPx);' + #10 +
    '    warpG = w;' + #10 +
    '    warpR = w + dir * (2.5 * infl);' + #10 +
    '    warpB = w - dir * (2.5 * infl);' + #10 +
    '    float pulse = 0.5 + 0.5 * sin(uTime * 5.0 - distPx * 0.06);' + #10 +
    '    glowCol = mix(vec3(0.0, 1.0, 0.85), vec3(1.0, 0.25, 0.95), 0.5 + 0.5 * sin(uTime * 1.7));' + #10 +
    '    glowAmt = infl2 * (0.45 + 0.55 * pulse);' + #10 +
    '  } else if (uHoverMode == 2) {' + #10 +
    // LIQUID VORTEX: soft rotation around the cursor (angle scaled by the
    // falloff -> zero at rim), prismatic RGB split via per-channel
    // rotation angles, flowing hue shift.
    '    float ang = infl * (0.30 + 0.10 * sin(uTime * 2.2));' + #10 +
    '    warpR = rot2(diffPx, ang * 1.10) - diffPx;' + #10 +
    '    warpG = rot2(diffPx, ang) - diffPx;' + #10 +
    '    warpB = rot2(diffPx, ang * 0.90) - diffPx;' + #10 +
    '    hue = infl * (0.9 + 0.5 * sin(uTime * 1.1));' + #10 +
    '    glowCol = vec3(0.35, 0.9, 1.0);' + #10 +
    '    glowAmt = infl2 * 0.35;' + #10 +
    '  } else if (uHoverMode == 4) {' + #10 +
    '    float infl4 = smoothstep(180.0, 0.0, distPx) * max(0.35, clamp(uHoverGlow, 0.0, 1.0));' + #10 +
    '    float infl42 = infl4 * infl4;' + #10 +
    '    float lens4 = -1.35 * infl4 * distPx;' + #10 +
    '    float ripple4 = 9.5 * infl42 * sin(distPx * 0.16 - uTime * 6.0);' + #10 +
    '    float swirl4 = 6.0 * infl42 * sin(distPx * 0.06 + uTime * 2.8);' + #10 +
    '    vec2 w4 = dir * (lens4 + ripple4) + tang * swirl4;' + #10 +
    '    warpG = w4;' + #10 +
    '    warpR = w4 + dir * (6.5 * infl4);' + #10 +
    '    warpB = w4 - dir * (6.5 * infl4);' + #10 +
    '    float band4 = exp(-pow((distPx - 125.0) / 32.0, 2.0));' + #10 +
    '    glowCol = vec3(0.35, 0.92, 1.0);' + #10 +
    '    glowAmt = band4 * infl4 * 0.85;' + #10 +
    '  } else {' + #10 +

    // HOLOGRAM: no UV distortion - rich pulsating colour / brightness aura.
    '    float pulse = 0.5 + 0.5 * sin(uTime * 2.6);' + #10 +
    '    glowCol = mix(vec3(0.30, 0.80, 1.0), vec3(0.85, 0.45, 1.0), pulse);' + #10 +
    '    glowAmt = infl2 * (0.55 + 0.35 * pulse);' + #10 +
    '  }' + #10 +
    '  vec2 warpGUV = warpG / uResolution;' + #10 +
    '  vec2 warpRUV = warpR / uResolution;' + #10 +
    '  vec2 warpBUV = warpB / uResolution;' + #10 +
    '  float alpha = texture(uTex, uv + warpGUV).a;' + #10 +
    '  vec3 col;' + #10 +
    '  col.r = texture(uTex, uv + warpRUV).r;' + #10 +
    '  col.g = texture(uTex, uv + warpGUV).g;' + #10 +
    '  col.b = texture(uTex, uv + warpBUV).b;' + #10 +
    // Prism: the vortex rotates each channel differently -> spectral split
    // at the swirl edges; plus the flowing hue rotation on the whole colour.
    '  if (uHoverMode == 2) col = hueShift(col, hue);' + #10 +
    // White catch-light glint on the glass lens (mode 0 only).
    '  if (uHoverMode == 0) {' + #10 +
    '    vec2 lightDir = normalize(vec2(-0.55, -0.85));' + #10 +
    '    vec2 toSpot = diffPx - lightDir * (R * 0.42);' + #10 +
    '    float spot = exp(-dot(toSpot, toSpot) / (R * 0.20 * R * 0.20));' + #10 +
    '    col += vec3(spot * infl * 0.6);' + #10 +
    '  }' + #10 +
    // Additive glow: base level so the effect always reads, boosted by the
    // Hover Glow slider.
    '  float boost = 0.85 + uHoverGlow * 0.65;' + #10 +
    '  col += glowCol * (glowAmt * boost);' + #10 +
    '  FragColor = vec4(col, alpha);' + #10 +
    '}';

var
  PartShader, DecShader, BlitVShader, BlitFShader: Cardinal;
begin
  PartShader := CompileShader(GL_COMPUTE_SHADER, PARTICLE_SRC);
  DecShader := CompileShader(GL_COMPUTE_SHADER, DECAY_SRC);
  if (PartShader = 0) or (DecShader = 0) then
    Exit;
  FParticleProgram := LinkProgram([PartShader]);
  FDecayProgram := LinkProgram([DecShader]);

  // Liquid-glass post program - BEST EFFORT: a compile / link failure must
  // not kill the whole overlay. On failure FBlitProgram stays 0,
  // DispatchBlitPass keeps FPostReady = False and the PBO readback falls
  // back to FOutputTex (the exact pre-glass pipeline).
  try
    BlitVShader := CompileShader(GL_VERTEX_SHADER, BLIT_VERT_SRC);
    BlitFShader := CompileShader(GL_FRAGMENT_SHADER, BLIT_FRAG_SRC);
    if (BlitVShader <> 0) and (BlitFShader <> 0) then
    begin
      FBlitProgram := LinkProgram([BlitVShader, BlitFShader]);
      if FBlitProgram <> 0 then
      begin
        glUseProgram(FBlitProgram);
        FLocB_Tex := glGetUniformLocation(FBlitProgram, 'uTex');
        FLocB_Resolution := glGetUniformLocation(FBlitProgram, 'uResolution');
        FLocB_MousePos := glGetUniformLocation(FBlitProgram, 'uMousePos');
        FLocB_Time := glGetUniformLocation(FBlitProgram, 'uTime');
        FLocB_HoverGlow := glGetUniformLocation(FBlitProgram, 'uHoverGlow');
        FLocB_HoverMode := glGetUniformLocation(FBlitProgram, 'uHoverMode');
        glUniform1i(FLocB_Tex, 0);   // the sampler is fixed to texture unit 0
        glUseProgram(0);
      end;
    end;
  except
    on E: Exception do
    begin
      FBlitProgram := 0;
      OutputDebugStringA(PAnsiChar('FormParticleizer liquid-glass post shader: ' + E.Message));
    end;
  end;

  if FParticleProgram <> 0 then
  begin
    glUseProgram(FParticleProgram);
    FLocP_DeltaTime := glGetUniformLocation(FParticleProgram, 'uDeltaTime');
    FLocP_Resolution := glGetUniformLocation(FParticleProgram, 'uResolution');
    FLocP_MousePos := glGetUniformLocation(FParticleProgram, 'uMousePos');
    FLocP_MouseVel := glGetUniformLocation(FParticleProgram, 'uMouseVel');
    FLocP_HoverRect := glGetUniformLocation(FParticleProgram, 'uHoverRect');
    FLocP_HoverGlow := glGetUniformLocation(FParticleProgram, 'uHoverGlow');
    FLocP_HoverRunnerGlow := glGetUniformLocation(FParticleProgram, 'uHoverRunnerGlow');
    FLocP_FocusRect := glGetUniformLocation(FParticleProgram, 'uFocusRect');
    FLocP_FocusGlow := glGetUniformLocation(FParticleProgram, 'uFocusGlow');
    FLocP_ClickPulse := glGetUniformLocation(FParticleProgram, 'uClickPulse');
    FLocP_ClickPos := glGetUniformLocation(FParticleProgram, 'uClickPos');
    FLocP_ParticleCount := glGetUniformLocation(FParticleProgram, 'uParticleCount');
    FLocP_Time := glGetUniformLocation(FParticleProgram, 'uTime');
    FLocP_AmbientCount := glGetUniformLocation(FParticleProgram, 'uAmbientCount');
    FLocP_BtnClickFlash := glGetUniformLocation(FParticleProgram, 'uBtnClickFlash');
    // Array uniforms are addressed by the name of their FIRST element
    // ('uDespawnRects[0]'), which is what glGetUniformLocation expects.
    FLocP_DespawnRects := glGetUniformLocation(FParticleProgram, 'uDespawnRects[0]');
    FLocP_DespawnFades := glGetUniformLocation(FParticleProgram, 'uDespawnFades[0]');
    FLocP_DespawnCount := glGetUniformLocation(FParticleProgram, 'uDespawnCount');
    FLocP_SpringK := glGetUniformLocation(FParticleProgram, 'uSpringK');
    FLocP_MouseForce := glGetUniformLocation(FParticleProgram, 'uMouseForce');
    FLocP_BgMode := glGetUniformLocation(FParticleProgram, 'uBgMode');
    FLocP_HoverMode := glGetUniformLocation(FParticleProgram, 'uHoverMode');
    FLocP_DespawnMode := glGetUniformLocation(FParticleProgram, 'uDespawnMode');
    FLocP_CursorRect := glGetUniformLocation(FParticleProgram, 'uCursorRect');
    FLocP_CursorBlink := glGetUniformLocation(FParticleProgram, 'uCursorBlink');
    FLocP_UIStyle := glGetUniformLocation(FParticleProgram, 'uUIStyle');
    FLocP_RenderPass := glGetUniformLocation(FParticleProgram, 'uRenderPass');
  end;
  if FDecayProgram <> 0 then
  begin
    glUseProgram(FDecayProgram);
    FLocD_Resolution := glGetUniformLocation(FDecayProgram, 'uResolution');
    FLocD_DecayFactor := glGetUniformLocation(FDecayProgram, 'uDecayFactor');
    FLocD_ParticleCount := glGetUniformLocation(FDecayProgram, 'uParticleCount');
  end;
  glUseProgram(0);
end;

{==============================================================================
  GL resources: SSBO, output texture, FBO
==============================================================================}
procedure TFormParticleizer.InitGLResources;
begin
  // Start with a zero-capacity SSBO. The buffer object is created here;
  // the actual storage is allocated on demand by EnsureSSBOCapacity the
  // first time RecomputeSlotLayout derives the real particle total
  // (ambient pool + one block per control) - there is no fixed
  // pre-allocation and no upper limit.
  FAllocatedParticles := 0;
  FActiveParticleCount := 0;
  FAmbientCount := 0;
  FBoundStart := 0;
  FBoundCount := 0;
  SetLength(FParticleCPU, 0);

  glGenBuffers(1, @FParticleSSBO);
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, FParticleSSBO);
  glBufferData(GL_SHADER_STORAGE_BUFFER, 0, nil, GL_DYNAMIC_COPY);
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, 0);

  // Core profile requires ONE vertex array to be bound for any draw call -
  // even for the attribute-less fullscreen triangle of the liquid-glass
  // post pass (its positions come from gl_VertexID). One empty VAO serves
  // the whole lifetime; if the entry point is missing the post pass simply
  // stays disabled (FPostReady = False).
  if Assigned(glGenVertexArrays) and (FVAO = 0) then
    glGenVertexArrays(1, @FVAO);
end;

function TFormParticleizer.EnsureSSBOCapacity(ATotalRequired: Cardinal): Boolean;
var
  OldBytes: NativeInt;
  NewCapacity: Cardinal;
begin
  Result := False;
  if ATotalRequired <= FAllocatedParticles then
    Exit;
  // Grow beyond the required count by 25 % so consecutive control additions
  // do not reallocate every frame. The capacity tracks the live demand only
  // - there is deliberately NO maximum.
  NewCapacity := Cardinal(Round(Int64(ATotalRequired) * 1.25));
  if NewCapacity < ATotalRequired then
    NewCapacity := ATotalRequired;  // rounding / overflow safety net
  OldBytes := Length(FParticleCPU);
  FAllocatedParticles := NewCapacity;
  SetLength(FParticleCPU, NativeInt(NewCapacity) * 32);
  // Zero ONLY the appended tail: the existing particle state in the CPU
  // mirror must survive, it re-seeds the GPU buffer after the realloc.
  if Length(FParticleCPU) > OldBytes then
    FillChar(FParticleCPU[OldBytes], Length(FParticleCPU) - OldBytes, 0);
  if FParticleSSBO <> 0 then
  begin
    glBindBuffer(GL_SHADER_STORAGE_BUFFER, FParticleSSBO);
    glBufferData(GL_SHADER_STORAGE_BUFFER, NativeInt(NewCapacity) * 32, nil, GL_DYNAMIC_COPY);
    glBindBuffer(GL_SHADER_STORAGE_BUFFER, 0);
  end;
  Result := True;
end;

function TFormParticleizer.RecomputeSlotLayout: Boolean;
var
  I: Integer;
  ScaleX, ScaleY: Single;
  BlockW, BlockH: Int64;
  Running: Int64;
  MaxTotal: Int64;
  OldStart, OldCap: Cardinal;
  Changed: Boolean;
begin
  // Dynamic SSBO layout with ZERO upper limits:
  //   [0 .. FAmbientCount)                                  -> ambient dust pool
  //   [FBoundStart .. FActiveParticleCount)                 -> one block per control
  // Each control's block is EXACTLY SlotW * SlotH particles (its own pixel
  // area, bounds scaled view->sim) and pixel (X, Y) is bound to the fixed
  // index SlotStart + (Y * SlotW + X). The blocks are assigned in control
  // order, so a stable control list yields stable indices for every pixel.
  if (FViewWidth > 0) and (FViewHeight > 0) then
  begin
    ScaleX := FSimWidth / FViewWidth;
    ScaleY := FSimHeight / FViewHeight;
  end
  else
  begin
    ScaleX := 1.0;
    ScaleY := 1.0;
  end;
  // Ambient pool: one dust particle per simulation pixel. Scales with the
  // surface, no cap.
  FAmbientCount := Cardinal(Int64(FSimWidth) * Int64(FSimHeight));
  if FAmbientCount < 1 then
    FAmbientCount := 1;
  FBoundStart := FAmbientCount;
  Running := FBoundStart;
  // Saturation ceiling far beyond any physically allocatable SSBO - it only
  // keeps the Cardinal arithmetic from wrapping in impossible scenarios.
  MaxTotal := Cardinal(High(Cardinal) - 1024);
  Changed := False;
  FControlsLock.Enter;
  try
    for I := 0 to High(FControls) do
    begin
      BlockW := Max(1, Round(FControls[I].Bounds.Right * ScaleX) - Round(FControls[I].Bounds.Left * ScaleX));
      BlockH := Max(1, Round(FControls[I].Bounds.Bottom * ScaleY) - Round(FControls[I].Bounds.Top * ScaleY));
      OldStart := FControls[I].SlotStart;
      OldCap := FControls[I].SlotCapacity;
      // A FIRST-TIME allocation (OldCap = 0) counts as a change too: the
      // caller must render + upload the fresh block in the SAME frame, so
      // every control is fully initialized from the very first scan and
      // value/text updates run as calm in-place morphs right away - never
      // as a "build up out of the cloud" on the first value change.
      if (OldCap = 0) or
         (OldStart <> Cardinal(Running)) or
         (OldCap <> Cardinal(BlockW * BlockH)) or
         (FControls[I].SlotW <> Cardinal(BlockW)) or
         (FControls[I].SlotH <> Cardinal(BlockH)) then
        Changed := True;
      FControls[I].SlotW := Cardinal(BlockW);
      FControls[I].SlotH := Cardinal(BlockH);
      FControls[I].SlotStart := Cardinal(Running);
      FControls[I].SlotCapacity := Cardinal(BlockW * BlockH);
      Running := Min(Running + BlockW * BlockH, MaxTotal);
    end;
  finally
    FControlsLock.Leave;
  end;
  FActiveParticleCount := Cardinal(Running);
  FBoundCount := FActiveParticleCount - FBoundStart;
  // Grow the SSBO (and CPU staging) when the demand exceeds the capacity.
  if EnsureSSBOCapacity(FActiveParticleCount) then
    Changed := True;
  Result := Changed;
end;

procedure TFormParticleizer.SeedAmbientParticles(StartIdx, EndIdx: Integer);
var
  I: Integer;
  P: PByte;
begin
  if Length(FParticleCPU) < NativeInt(EndIdx + 1) * 32 then
    Exit;
  for I := StartIdx to EndIdx do
  begin
    P := @FParticleCPU[I * 32];
    PSingle(P + 0)^ := Random;
    PSingle(P + 4)^ := Random;
    PSingle(P + 8)^ := (Random - 0.5) * 0.01;
    PSingle(P + 12)^ := (Random - 0.5) * 0.01;
    PSingle(P + 16)^ := -1;              // homePos.x = -1 marks ambient
    PSingle(P + 20)^ := -1;
    PCardinal(P + 24)^ := $8040A0FF;     // soft blue-white dust
    PCardinal(P + 28)^ := 0;             // flags = ambient
  end;
end;

procedure TFormParticleizer.UploadSSBO;
var
  ActiveBytes: NativeInt;
begin
  if FParticleSSBO = 0 then
    Exit;
  // Refresh the active prefix [0..FActiveParticleCount) via glBufferSubData.
  // The buffer is allocated at FAllocatedParticles*32 (grown on demand by
  // EnsureSSBOCapacity), so this never reallocates - a changed particle
  // total within the capacity is a single cheap sub-data upload, no buffer
  // orphaning, no driver-side re-allocation stall.
  if FActiveParticleCount = 0 then
    Exit;
  if NativeInt(FActiveParticleCount) * 32 > Length(FParticleCPU) then
    Exit;
  ActiveBytes := NativeInt(FActiveParticleCount) * 32;
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, FParticleSSBO);
  if Assigned(glBufferSubData) then
    glBufferSubData(GL_SHADER_STORAGE_BUFFER, 0, ActiveBytes, Pointer(FParticleCPU))
  else
    glBufferData(GL_SHADER_STORAGE_BUFFER, ActiveBytes, Pointer(FParticleCPU), GL_DYNAMIC_COPY);
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, 0);
end;

procedure TFormParticleizer.UploadSlot(SlotStart, SlotCap: Cardinal);
var
  Offset, Size: NativeInt;
begin
  if FParticleSSBO = 0 then
    Exit;
  if (SlotCap = 0) or (SlotStart >= FAllocatedParticles) then
    Exit;
  // Clamp the slot to the currently allocated SSBO capacity.
  if NativeInt(SlotStart) + NativeInt(SlotCap) > NativeInt(FAllocatedParticles) then
    SlotCap := Cardinal(FAllocatedParticles) - SlotStart;
  // Partial upload of ONE control's slot [SlotStart .. SlotStart+SlotCap)
  // via glBufferSubData with an offset. Every other slot and the ambient
  // pool on the GPU are left completely untouched, so a morph / spawn /
  // despawn of one control never interrupts the drifting background or
  // disturbs a single particle of any other control.
  Offset := NativeInt(SlotStart) * 32;
  Size := NativeInt(SlotCap) * 32;
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, FParticleSSBO);
  if Assigned(glBufferSubData) then
    glBufferSubData(GL_SHADER_STORAGE_BUFFER, Offset, Size, @FParticleCPU[NativeInt(SlotStart) * 32])
  else
  begin
    // No glBufferSubData: fall back to a full re-upload of the active
    // prefix. Still correct, just uploads everything.
    glBufferData(GL_SHADER_STORAGE_BUFFER, NativeInt(FActiveParticleCount) * 32, Pointer(FParticleCPU), GL_DYNAMIC_COPY);
  end;
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, 0);
end;

procedure TFormParticleizer.UpdateSimResolution(ViewW, ViewH: Integer);
var
  Scale: Single;
begin
  FViewWidth := ViewW;
  FViewHeight := ViewH;
  // Resolution scaling driven by the SimResolutionScale property
  // (constructor default 1.0 = full 1:1 sharpness). Below
  // FULLSCREEN_VIEW_W/H (1600x1000) we render 1:1 for full sharpness so
  // windowed-mode text stays crisp; above it we scale to
  // Round(View * SimResolutionScale), shrinking the whole working set
  // proportionally while keeping the sim sharp enough for legible
  // captions.
  if (ViewW > FULLSCREEN_VIEW_W) or (ViewH > FULLSCREEN_VIEW_H) then
    Scale := FSimResolutionScale
  else
    Scale := 1.0;
  FSimWidth := Max(2, Round(ViewW * Scale));
  FSimHeight := Max(2, Round(ViewH * Scale));
end;

{==============================================================================
  Per-frame compute dispatch
==============================================================================}
procedure TFormParticleizer.DispatchDecayPass;
var
  GroupsX, GroupsY: Cardinal;
begin
  if (FDecayProgram = 0) or (FTexWidth <= 0) or (FTexHeight <= 0) then
    Exit;
  glUseProgram(FDecayProgram);
  glBindImageTexture(0, FOutputTex, 0, 0, 0, GL_READ_WRITE, GL_RGBA8);
  glUniform2f(FLocD_Resolution, FTexWidth, FTexHeight);
  glUniform1f(FLocD_DecayFactor, FTrailPersistence);
  // uParticleCount is forwarded to both compute shaders; the decay pass is
  // dispatched per output pixel, so the value is informational there. If
  // the GLSL compiler stripped the unused uniform the location is -1 and
  // the upload is skipped.
  if FLocD_ParticleCount >= 0 then
    glUniform1ui(FLocD_ParticleCount, FActiveParticleCount);
  GroupsX := (Cardinal(FTexWidth) + 15) div 16;
  GroupsY := (Cardinal(FTexHeight) + 15) div 16;
  glDispatchCompute(GroupsX, GroupsY, 1);
  glMemoryBarrier(GL_SHADER_IMAGE_ACCESS_BARRIER_BIT);
  glUseProgram(0);
end;

procedure TFormParticleizer.ApplyMouseStateUniforms(ADeltaTime: Double);
var
  MX, MY, MDX, MDY: Single;
  CPulse: Single;
  BtnFlash: Single;
  CX, CY: Single;
  HoverIdx: Integer;
  HoverRect: array[0..3] of Single;
  // Soft temporal hover fading: MouseInside = cursor within the form
  // (FMouseX >= 0, cleared by DoMouseLeave); RunnerWanted = hovered control
  // is large & rectangular. HoverTarget / RunnerTarget / FadeDt drive the
  // frame-rate independent exponential easing of FCurrentHoverGlow /
  // FHoverRunnerGlow below.
  MouseInside: Boolean;
  RunnerWanted: Boolean;
  HoverTarget, RunnerTarget, FadeDt: Single;
  FocusIdx: Integer;
  FocusRect: array[0..3] of Single;
  FocusGlow: Single;
  BlinkAccum: Single;
  CursorOn: Boolean;
  CursorRect: array[0..3] of Single;
  CursorBlink: Single;
  Ctl: TParticleControl;
  ScaleX, ScaleY: Single;
  // Multi-despawn uniform staging: flat vec4 array (glUniform4fv layout) +
  // per-control fade, both sized MAX_DESPAWN_SLOTS.
  DespawnRects: array[0..MAX_DESPAWN_SLOTS * 4 - 1] of Single;
  DespawnFades: array[0..MAX_DESPAWN_SLOTS - 1] of Single;
  DespawnCount: Integer;
  S, DIdx, Base: Integer;
  CurTxt: string;
  TxtSize: TSize;
  FontH: HFONT;
  OldFont: HGDIOBJ;
  PadLeft, CurW: Single;
begin
  FMouseLock.Enter;
  try
    MX := FMouseX;
    MY := FMouseY;
    MDX := FMouseDX;
    MDY := FMouseDY;
    FMouseDX := 0;
    FMouseDY := 0;
    CPulse := FClickPulse;
    BtnFlash := FBtnClickFlash;
    CX := FClickX;
    CY := FClickY;
    HoverIdx := FHoveredIndex;
    FocusIdx := FFocusedIndex;
    BlinkAccum := FCursorBlinkAccum;
    CursorOn := FCursorOnPhase;
  finally
    FMouseLock.Leave;
  end;

  // The UI thread stores mouse / click coords in VIEW pixels, but the
  // compute shaders run at (FSimWidth, FSimHeight) and divide every
  // position by uResolution = (FSimWidth, FSimHeight). Scale view->sim
  // here so the shader's uMousePos / uResolution still yields the correct
  // UV in both windowed (1:1) and half-res fullscreen (2:1) modes.
  if FViewWidth > 0 then
    ScaleX := FSimWidth / FViewWidth
  else
    ScaleX := 1.0;
  if FViewHeight > 0 then
    ScaleY := FSimHeight / FViewHeight
  else
    ScaleY := 1.0;

  glUniform2f(FLocP_MousePos, MX * ScaleX, MY * ScaleY);
  glUniform2f(FLocP_MouseVel, MDX * ScaleX, MDY * ScaleY);
  // Cache the sim-space mouse position for the liquid-glass post pass:
  // DispatchBlitPass runs on THIS same render thread right after the
  // compute dispatch and reads the two fields lock-free (single writer).
  FMouseSimX := MX * ScaleX;
  FMouseSimY := MY * ScaleY;

  // Soft temporal hover fading (no snap-on at control edges). The
  // cursor counts as inside the form while FMouseX >= 0 (DoMouseLeave
  // resets it to -1). The glow target is FHoverGlowStrength - INDEPENDENT
  // of whether the cursor sits over empty background or over a control.
  // The LED rim runner target is 1.0 only while the hovered control is
  // large & rectangular (Bounds >= 55 x 22 view px) - small TCheckBox /
  // TRadioButton / TLabel never light the runner, TButton / TMemo /
  // TStringGrid / TTreeView / TComboBox / TImage / TProgressBar /
  // TTrackBar and the like do.
  MouseInside := MX >= 0;
  // Frame-rate independent exponential easing; dt is clamped so a frame
  // stall cannot jump the fade. Written ONLY here on the render thread -
  // no lock needed.
  FadeDt := Min(0.1, Single(ADeltaTime));
  if MouseInside then
    HoverTarget := FHoverGlowStrength
  else
    HoverTarget := 0.0;
  FCurrentHoverGlow := FCurrentHoverGlow +
    (HoverTarget - FCurrentHoverGlow) * Min(1.0, FadeDt * HOVER_FADE_RATE);

  if (HoverIdx >= 0) and (HoverIdx < Length(FControls)) then
  begin
    FControlsLock.Enter;
    try
      Ctl := FControls[HoverIdx];
    finally
      FControlsLock.Leave;
    end;
    HoverRect[0] := Ctl.Bounds.Left * ScaleX;
    HoverRect[1] := Ctl.Bounds.Top * ScaleY;
    HoverRect[2] := (Ctl.Bounds.Right - Ctl.Bounds.Left) * ScaleX;
    HoverRect[3] := (Ctl.Bounds.Bottom - Ctl.Bounds.Top) * ScaleY;
    RunnerWanted := MouseInside and
      ((Ctl.Bounds.Right - Ctl.Bounds.Left) >= HOVER_RUNNER_MIN_W) and
      ((Ctl.Bounds.Bottom - Ctl.Bounds.Top) >= HOVER_RUNNER_MIN_H);
  end
  else
  begin
    HoverRect[0] := -1;
    HoverRect[1] := -1;
    HoverRect[2] := -1;
    HoverRect[3] := -1;
    RunnerWanted := False;
  end;
  if RunnerWanted then
    RunnerTarget := 1.0
  else
    RunnerTarget := 0.0;
  FHoverRunnerGlow := FHoverRunnerGlow +
    (RunnerTarget - FHoverRunnerGlow) * Min(1.0, FadeDt * HOVER_RUNNER_FADE_RATE);

  glUniform4f(FLocP_HoverRect, HoverRect[0], HoverRect[1], HoverRect[2], HoverRect[3]);
  // uHoverGlow is the SOFT-faded field, not the raw slider: the flashlight,
  // all hover mode colours and the LED runner fade in and out smoothly
  // everywhere inside the form.
  glUniform1f(FLocP_HoverGlow, FCurrentHoverGlow);
  // uHoverRunnerGlow: 0..1 envelope of the continuous rim runner while
  // hovering a large control (the shader orbits it with uTime * 2.6; the
  // click flash boosts on top via uBtnClickFlash).
  glUniform1f(FLocP_HoverRunnerGlow, FHoverRunnerGlow);
  glUniform1f(FLocP_ClickPulse, CPulse);
  glUniform2f(FLocP_ClickPos, CX * ScaleX, CY * ScaleY);
  // uBtnClickFlash drives the decaying edge-flash on the last clicked
  // button (1.0 -> 0.0 over ~0.25 s). Set to 1.0 by MouseDown on a button.
  glUniform1f(FLocP_BtnClickFlash, BtnFlash);

  // Focus rim glow: if a pctEdit is focused, send its sim-space rect + a
  // subtle glow so the shader lights up the edit's rim (uFocusRect). This is
  // calmer than the hover / LED glow - it stays steady while the edit is
  // focused, signalling "you are typing here".
  FocusRect[0] := -1; FocusRect[1] := -1; FocusRect[2] := -1; FocusRect[3] := -1;
  FocusGlow := 0;
  if (FocusIdx >= 0) and (FocusIdx < Length(FControls)) then
  begin
    FControlsLock.Enter;
    try
      Ctl := FControls[FocusIdx];
    finally
      FControlsLock.Leave;
    end;
    if (Ctl.CtlType = pctEdit) and Ctl.Visible and not Ctl.Despawning then
    begin
      FocusRect[0] := Ctl.Bounds.Left * ScaleX;
      FocusRect[1] := Ctl.Bounds.Top * ScaleY;
      FocusRect[2] := (Ctl.Bounds.Right - Ctl.Bounds.Left) * ScaleX;
      FocusRect[3] := (Ctl.Bounds.Bottom - Ctl.Bounds.Top) * ScaleY;
      // Subtle: half the hover-glow strength so the rim reads as a soft focus
      // frame, not a bright ring competing with the caret.
      FocusGlow := FHoverGlowStrength * 0.5;
    end;
  end;
  glUniform4f(FLocP_FocusRect, FocusRect[0], FocusRect[1], FocusRect[2], FocusRect[3]);
  glUniform1f(FLocP_FocusGlow, FocusGlow);

  // Cursor caret (pctEdit): uCursorBlink is a smooth 0..1 envelope over the
  // 1 s blink cycle (the positive half of a sine - bright pulse during the
  // on-phase 0..0.5 s, zero during the off-phase 0.5..1 s). uCursorRect is a
  // thin vertical strip in SIM pixels sitting just past the focused edit's
  // text end; -1 when no edit is focused OR the blink is in its off-phase.
  // The text width is measured with the SAME font RenderControlToCanvas draws
  // (same height / weight / family) so the caret lands exactly after the last
  // typed character. The caret is rendered entirely in the shader from these
  // two uniforms - it NEVER triggers RenderAndAssignSlot / UploadSlot, so the
  // mouse-deformation of the edit stays untouched by the blink.
  CursorBlink := 0;
  CursorRect[0] := -1; CursorRect[1] := -1; CursorRect[2] := -1; CursorRect[3] := -1;
  if CursorOn then
    CursorBlink := Max(0, Sin(BlinkAccum * 2 * Pi));
  if (FocusIdx >= 0) and (FocusIdx < Length(FControls)) and CursorOn and (FDIBDC <> 0) then
  begin
    FControlsLock.Enter;
    try
      Ctl := FControls[FocusIdx];
    finally
      FControlsLock.Leave;
    end;
    if (Ctl.CtlType = pctEdit) and Ctl.Visible and not Ctl.Despawning then
    begin
      CurTxt := Ctl.Text;
      PadLeft := Round(12 * ScaleX);
      CurW := Max(2, Round(2 * ScaleX));
      TxtSize.cx := 0;
      TxtSize.cy := 0;
      // Font height mirrors RenderControlToCanvas: 0.48 * sim-scaled control
      // height, negative = character height, bold Segoe UI, ClearType.
      FontH := CreateFont(
        -Max(8, Round((Ctl.Bounds.Bottom - Ctl.Bounds.Top) * ScaleY * 0.48)),
        0, 0, 0, FW_BOLD, 0, 0, 0, DEFAULT_CHARSET,
        OUT_TT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
        DEFAULT_PITCH or FF_DONTCARE, 'Segoe UI');
      if FontH <> 0 then
      begin
        OldFont := SelectObject(FDIBDC, FontH);
        if Length(CurTxt) > 0 then
          GetTextExtentPoint32W(FDIBDC, PChar(CurTxt), Length(CurTxt), TxtSize);
        CursorRect[0] := Ctl.Bounds.Left * ScaleX + PadLeft + TxtSize.cx;
        CursorRect[1] := Ctl.Bounds.Top * ScaleY;
        CursorRect[2] := CurW;
        CursorRect[3] := (Ctl.Bounds.Bottom - Ctl.Bounds.Top) * ScaleY;
        SelectObject(FDIBDC, OldFont);
        DeleteObject(FontH);
      end;
    end;
  end;
  glUniform4f(FLocP_CursorRect, CursorRect[0], CursorRect[1], CursorRect[2], CursorRect[3]);
  glUniform1f(FLocP_CursorBlink, CursorBlink);

  // Multi-despawn uniforms: build the uDespawnRects / uDespawnFades arrays
  // from ALL active despawn slots, so up to MAX_DESPAWN_SLOTS controls can
  // dissolve SIMULTANEOUSLY (hiding a TPanel makes every child despawn in
  // the same overlay scan -> one shared smoke cloud). Read under
  // FControlsLock (the same lock the arming / TickDespawn paths use).
  DespawnCount := 0;
  for S := 0 to MAX_DESPAWN_SLOTS * 4 - 1 do
    DespawnRects[S] := 0;
  for S := 0 to MAX_DESPAWN_SLOTS - 1 do
    DespawnFades[S] := 0;
  FControlsLock.Enter;
  try
    for S := 0 to MAX_DESPAWN_SLOTS - 1 do
      if FDespawnSlots[S].Active then
      begin
        DIdx := FDespawnSlots[S].ControlIdx;
        if (DIdx >= 0) and (DIdx < Length(FControls)) then
        begin
          Ctl := FControls[DIdx];
          Base := DespawnCount * 4;
          DespawnRects[Base + 0] := Ctl.Bounds.Left * ScaleX;
          DespawnRects[Base + 1] := Ctl.Bounds.Top * ScaleY;
          DespawnRects[Base + 2] := (Ctl.Bounds.Right - Ctl.Bounds.Left) * ScaleX;
          DespawnRects[Base + 3] := (Ctl.Bounds.Bottom - Ctl.Bounds.Top) * ScaleY;
          // Per-rect fade 1.0 -> 0.0: each control dissolves on its own
          // schedule (they may have been armed at different times).
          DespawnFades[DespawnCount] := EnsureRange(FDespawnSlots[S].Timer / DESPAWN_DURATION, 0.0, 1.0);
          Inc(DespawnCount);
          if DespawnCount >= MAX_DESPAWN_SLOTS then
            Break;
        end;
      end;
  finally
    FControlsLock.Leave;
  end;
  // Upload the whole arrays; uDespawnCount gates what the shader reads.
  if FLocP_DespawnCount >= 0 then
    glUniform1i(FLocP_DespawnCount, DespawnCount);
  if FLocP_DespawnRects >= 0 then
    glUniform4fv(FLocP_DespawnRects, MAX_DESPAWN_SLOTS, @DespawnRects[0]);
  if FLocP_DespawnFades >= 0 then
    glUniform1fv(FLocP_DespawnFades, MAX_DESPAWN_SLOTS, @DespawnFades[0]);

  // Live-tunable effect uniforms (forwarded every frame so changing the
  // public properties is instant - no mask rebuild or SSBO re-upload).
  if FLocP_SpringK >= 0 then
    glUniform1f(FLocP_SpringK, FSpringStiffness);
  if FLocP_MouseForce >= 0 then
    glUniform1f(FLocP_MouseForce, FMouseRepelForce);
  if FLocP_BgMode >= 0 then
    glUniform1i(FLocP_BgMode, Ord(FBackgroundEffect));
  // Hover interaction mode (repel / magnet / vortex / glow / liquid warp)
  // - live tunable, no rebuild or re-upload needed.
  if FLocP_HoverMode >= 0 then
    glUniform1i(FLocP_HoverMode, Ord(FHoverEffect));
  if FLocP_DespawnMode >= 0 then
    glUniform1i(FLocP_DespawnMode, Ord(FDespawnEffect));
  // Visual UI style (SolidFluid / Holographic) - read by the particle
  // shader's bound-particle render branch. Live-tunable: switching UIStyle is
  // instant, with no mask rebuild / SSBO re-upload.
  if FLocP_UIStyle >= 0 then
    glUniform1i(FLocP_UIStyle, Ord(FUIStyle));
end;

procedure TFormParticleizer.DispatchComputeFrame(DeltaTime, TimeSec: Double);
var
  TotalGroups: Int64;
begin
  if (FParticleProgram = 0) or (FParticleSSBO = 0) or (FTexWidth <= 0) then
    Exit;
  glUseProgram(FParticleProgram);
  glBindBufferBase(GL_SHADER_STORAGE_BUFFER, 0, FParticleSSBO);
  glBindImageTexture(0, FOutputTex, 0, 0, 0, GL_READ_WRITE, GL_RGBA8);

  glUniform1f(FLocP_DeltaTime, DeltaTime);
  glUniform1f(FLocP_Time, TimeSec);
  glUniform2f(FLocP_Resolution, FTexWidth, FTexHeight);
  ApplyMouseStateUniforms(DeltaTime);
  glUniform1ui(FLocP_ParticleCount, FActiveParticleCount);
  // uAmbientCount is the ACTIVE dust count (pool * AmbientDensity) and drives
  // the per-particle ambient budget gate directly on the GPU - no mask
  // rebuild, no SSBO re-upload when AmbientDensity changes.
  if FLocP_AmbientCount >= 0 then
    glUniform1ui(FLocP_AmbientCount, Cardinal(Round(FAmbientCount * FAmbientDensity)));

  // 1D dispatch over the exact active particle count: one work group of
  // local_size_x = 256 covers 256 particles, so (FActiveParticleCount + 255)
  // div 256 groups simulate the whole field. The shader reads the particle
  // index straight from gl_GlobalInvocationID.x.
  //
  // TWO-PASS RENDER SCHEDULE (uRenderPass) against the 1 px flicker at
  // glyph edges and the bottom/right control border:
  //   Pass 0: full physics (incl. SSBO pos/vel writeback) + image writes
  //           for the gapless BODY layer (flags 1u, direct splat) and the
  //           ambient dust (flags 0u).
  //   Barrier: GL_SHADER_IMAGE_ACCESS_BARRIER_BIT completes pass 0's image
  //           writes before pass 1 overwrites those pixels;
  //           GL_SHADER_STORAGE_BARRIER_BIT publishes pass 0's SSBO
  //           writeback so pass 1 reads the ALREADY integrated positions -
  //           without it text could lag one frame behind the body.
  //   Pass 1: NO physics (nothing is integrated twice), image writes for
  //           the text / edge pixels (flags 2u) ONLY - every glyph pixel is
  //           the final, unconditional value of its pixel.
  TotalGroups := (Int64(FActiveParticleCount) + 255) div 256;
  if TotalGroups > 0 then
  begin
    glUniform1i(FLocP_RenderPass, 0);
    glDispatchCompute(Cardinal(TotalGroups), 1, 1);
    glMemoryBarrier(GL_SHADER_IMAGE_ACCESS_BARRIER_BIT or GL_SHADER_STORAGE_BARRIER_BIT);
    glUniform1i(FLocP_RenderPass, 1);
    glDispatchCompute(Cardinal(TotalGroups), 1, 1);
    // pbeSnowMelt: optional third pass (uRenderPass == 2). The image
    // barrier below first publishes pass 1's text writes - every control
    // then sits in uOutput with alpha >= 0.9, giving the snow / meltwater
    // layer a pixel-accurate collision map of all controls. The trailing
    // barrier publishes the snow writes for the blit / readback that
    // follow.
    if FBackgroundEffect = pbeSnowMelt then
    begin
      glMemoryBarrier(GL_SHADER_IMAGE_ACCESS_BARRIER_BIT);
      glUniform1i(FLocP_RenderPass, 2);
      glDispatchCompute(Cardinal(TotalGroups), 1, 1);
      glMemoryBarrier(GL_SHADER_IMAGE_ACCESS_BARRIER_BIT);
    end;
  end;
  glMemoryBarrier(GL_SHADER_STORAGE_BARRIER_BIT or GL_SHADER_IMAGE_ACCESS_BARRIER_BIT);
  glUseProgram(0);

  FMouseLock.Enter;
  try
    FClickPulse := Max(0, FClickPulse - Single(DeltaTime) * 2.5);
    // uBtnClickFlash decays slowly (~0.6 s at * 1.6) so the LED-strip runner
    // has time to travel once, calmly and visibly, around the button rim.
    FBtnClickFlash := Max(0, FBtnClickFlash - Single(DeltaTime) * 1.6);
    // Caret blink: accumulate time over a 1 s cycle and set the on-phase for
    // the first 0.5 s. The phase drives uCursorRect (sent only during the
    // on-phase) + uCursorBlink (a smooth sine envelope) in
    // ApplyMouseStateUniforms. The caret is rendered ENTIRELY in the shader -
    // the blink NEVER triggers RenderAndAssignSlot / UploadSlot, so the
    // mouse-deformation of the focused edit stays untouched by the blink.
    FCursorBlinkAccum := FCursorBlinkAccum + Single(DeltaTime);
    if FCursorBlinkAccum >= 1.0 then
      FCursorBlinkAccum := FCursorBlinkAccum - 1.0;
    FCursorOnPhase := FCursorBlinkAccum < 0.5;
  finally
    FMouseLock.Leave;
  end;
end;

{==============================================================================
  Liquid-glass post pass (the final SCREEN shader)

  Renders the finished uOutput image into FPostTex through an attribute-less
  fullscreen triangle, sampling it with a continuous mode-specific UV warp
  around uMousePos inside a 110 px radius (smoothstep falloff to exactly
  zero at the rim): mode 0 = liquid-glass lens + water rings + 3-5 px
  chromatic aberration + cyan/white rim, mode 1 = gravitational contraction
  + pulsing neon glow, mode 2 = liquid vortex rotation + prismatic hue
  shift, mode 3 = pure holographic aura, mode 4 = liquid warp (smooth
  water-lens + ripple refraction over a 140 px radius scaled by uHoverGlow,
  screen/texture-aligned mouse Y so the lens centers exactly on the cursor,
  subtle chromatic aberration, no black gaps). Runs AFTER DispatchComputeFrame
  on the same render thread and BEFORE the PBO readback, so Skia receives
  the refracted image. No particle moves: the warp acts purely on the
  SAMPLED UVs (texture() reads between pixels), which is why no black
  holes can open and text stays razor sharp on every theme.
==============================================================================}
procedure TFormParticleizer.DispatchBlitPass(TimeSec: Double);
begin
  // Fallback: no post program / target (driver without FBOs, shader compile
  // failed) - the readback stays on FOutputTex, i.e. the pre-glass pipeline.
  FPostReady := False;
  if (FBlitProgram = 0) or (FTexWidth <= 0) or (FTexHeight <= 0) or
     (FPostTex = 0) or (FBlitFBO = 0) or (not FPostFBOOk) or (FVAO = 0) then
    Exit;
  // The compute passes wrote uOutput via imageStore: make those writes
  // visible to the fragment shader's texture fetches.
  glMemoryBarrier(GL_TEXTURE_FETCH_BARRIER_BIT);
  glUseProgram(FBlitProgram);
  glBindFramebuffer(GL_FRAMEBUFFER, FBlitFBO);
  glViewport(0, 0, FTexWidth, FTexHeight);
  glActiveTexture(GL_TEXTURE0);
  glBindTexture(GL_TEXTURE_2D, FOutputTex);
  glUniform2f(FLocB_Resolution, FTexWidth, FTexHeight);
  glUniform2f(FLocB_MousePos, FMouseSimX, FMouseSimY);
  glUniform1f(FLocB_Time, TimeSec);
  // Same live-tunable knobs the particle shader gets: Hover Glow boosts
  // the glossy highlight and scales the liquid-warp amplitude (mode 4);
  // uHoverMode 3 (glow only) skips the geometry warp; vortex mode swirls
  // a little harder.
  glUniform1f(FLocB_HoverGlow, FHoverGlowStrength);
  glUniform1i(FLocB_HoverMode, Ord(FHoverEffect));
  glBindVertexArray(FVAO);
  glDrawArrays(GL_TRIANGLES, 0, 3);
  glBindVertexArray(0);
  glBindTexture(GL_TEXTURE_2D, 0);
  glBindFramebuffer(GL_FRAMEBUFFER, 0);
  glUseProgram(0);
  FPostReady := True;
end;

{==============================================================================
  Layout mask

  GDI paints the controls into an offscreen DIB. Because GDI ignores
  alpha, every pixel ends up opaque - including the black background.
  The alpha fix below restores the "painted / not painted" semantics by
  zeroing alpha on pure black pixels and setting alpha=255 everywhere
  else.

  For labels this is exactly what we want: the label rectangle is filled
  with black, the text is drawn in white on top, so only the text pixels
  survive the alpha fix and the label becomes a pure text silhouette.
==============================================================================}
procedure TFormParticleizer.QueueSpawn(AIdx: Integer);
begin
  // Append a spawn request (FControls index) to the FIFO. Processed by
  // RebuildLayoutMaskIfNeeded on the render thread - each queued control's
  // slot is scattered (swarm formation) and uploaded alone, so the
  // background and every other slot keep running untouched. Call WITHOUT
  // holding FControlsLock (lock ordering discipline).
  FLayoutMaskLock.Enter;
  try
    SetLength(FSpawnQueue, Length(FSpawnQueue) + 1);
    FSpawnQueue[High(FSpawnQueue)] := AIdx;
  finally
    FLayoutMaskLock.Leave;
  end;
end;

procedure TFormParticleizer.MarkLayoutDirty;
begin
  FLayoutMaskLock.Enter;
  try
    FLayoutDirty := True;
  finally
    FLayoutMaskLock.Leave;
  end;
end;

procedure TFormParticleizer.FixAlphaMask(AIsPNG: Boolean);
var
  Px: PCardinal;
  PixIdx: Integer;
  A: Byte;
begin
  // Walk the GDI DIB (which the caller has already cleared to black and
  // painted control(s) into) and decide per pixel whether it is opaque or
  // transparent, then copy the finished mask into FLayoutMask under the lock.
  //  - Non-PNG (labels / buttons / edits): pure-black -> transparent (the
  //    black rect background), everything else -> opaque (text + body fill).
  //    This turns labels into pure text silhouettes and keeps buttons opaque.
  //  - PNG / native: use the SOURCE alpha channel (preserved verbatim by
  //    StretchDIBits' SRCCOPY into the 32-bit DIB) with the same alpha > 10
  //    rule the 1:1 pixel scan applies, so faint anti-aliased edges /
  //    glows survive while true transparent background stays inactive.
  //    A non-black RGB fallback is OR-ed in so the PNG also renders fully
  //    if a GDI path ever zeroes the alpha byte. Pure-black-zero-alpha
  //    (true transparent background) still drops.
  if FDIBDC = 0 then
    Exit;
  Px := PCardinal(FDIBBits);
  for PixIdx := 0 to (FTexWidth * FTexHeight) - 1 do
  begin
    if AIsPNG then
    begin
      A := Byte(Px^ shr 24);
      if (A > 10) or ((Px^ and $00FFFFFF) <> 0) then
        Px^ := Px^ or $FF000000       // visible PNG pixel (alpha > 10 or non-black)
      else
        Px^ := 0;                     // true transparent background
    end
    else
    begin
      if (Px^ and $00FFFFFF) = 0 then
        Px^ := 0                      // pure black -> transparent background
      else
        Px^ := Px^ or $FF000000;      // anything else -> opaque
    end;
    Inc(Px);
  end;
  FLayoutMaskLock.Enter;
  try
    if Length(FLayoutMask) >= FTexWidth * FTexHeight * 4 then
      System.Move(FDIBBits^, Pointer(FLayoutMask)^, FTexWidth * FTexHeight * 4);
  finally
    FLayoutMaskLock.Leave;
  end;
end;

procedure TFormParticleizer.RenderControlToCanvas(const ACtl: TParticleControl; AIndex: Integer);
var
  R: TRect;
  BrushCol: COLORREF;
  Br: HBRUSH;
  OldObj: HGDIOBJ;
  TextLen: Integer;
  URect: TRect;
  BI: TBitmapInfo;
  ScaleX, ScaleY: Single;
  CornerRadius: Integer;
  FontH: HFONT;
  OldFont: HGDIOBJ;
  BorderCol: COLORREF;
  Pen: HPEN;
  PaddingLeft: Integer;
  DrawStr: string;
  DrawFlags: Cardinal;
begin
  if (not ACtl.Visible) or (FDIBDC = 0) then
    Exit;

  // Control bounds are stored in VIEW pixels (the UI thread writes them via
  // the overlay scan). The DIB is sim-sized (FSimWidth x FSimHeight),
  // so scale every control rect view->sim before painting - otherwise
  // controls would paint outside the DIB in half-res fullscreen and the
  // mask would lose them entirely.
  if FViewWidth > 0 then
    ScaleX := FSimWidth / FViewWidth
  else
    ScaleX := 1.0;
  if FViewHeight > 0 then
    ScaleY := FSimHeight / FViewHeight
  else
    ScaleY := 1.0;
  R := Rect(
    Round(ACtl.Bounds.Left * ScaleX),
    Round(ACtl.Bounds.Top * ScaleY),
    Round(ACtl.Bounds.Right * ScaleX),
    Round(ACtl.Bounds.Bottom * ScaleY));

  // ACtl.Color is packed 0xAARRGGBB (FMX TAlphaColor layout). GDI wants
  // COLORREF = 0x00BBGGRR, so extract R/G/B from the upper three bytes.
  BrushCol := RGB(Byte((ACtl.Color shr 16) and $FF), Byte((ACtl.Color shr 8) and $FF), Byte((ACtl.Color shr 0) and $FF));

  // Rounded-corner radius for buttons / edits, in SIM pixels (14px design
  // radius scaled view->sim). RoundRect wants the full ellipse diameter = 2*r.
  CornerRadius := Round(14 * ScaleX);
  if CornerRadius < 2 then
    CornerRadius := 2;

  case ACtl.CtlType of
    pctButton:
      begin
        // Rounded rectangle: every pixel inside the rounded shape becomes
        // opaque, so the button is a dense particle capsule with rounded
        // corners. NULL_PEN avoids a GDI border outline; the corner radius
        // scales with the view->sim factor so it stays proportional at
        // half-res fullscreen.
        Br := CreateSolidBrush(BrushCol);
        OldObj := SelectObject(FDIBDC, Br);
        SelectObject(FDIBDC, GetStockObject(NULL_PEN));
        RoundRect(FDIBDC, R.Left, R.Top, R.Right, R.Bottom, CornerRadius * 2, CornerRadius * 2);
        SelectObject(FDIBDC, OldObj);
        DeleteObject(Br);
      end;
    pctEdit:
      begin
        // Dark rounded-rect fill = the field body. NULL_PEN so the fill has
        // no GDI outline; the body pixels become body-flag particles.
        Br := CreateSolidBrush(BrushCol);
        OldObj := SelectObject(FDIBDC, Br);
        SelectObject(FDIBDC, GetStockObject(NULL_PEN));
        RoundRect(FDIBDC, R.Left, R.Top, R.Right, R.Bottom, CornerRadius * 2, CornerRadius * 2);
        SelectObject(FDIBDC, OldObj);
        DeleteObject(Br);
        // Fine lighter border: lighten the fill ~48 per channel (clamped) and
        // overdraw the rounded outline with a 1px pen + HOLLOW_BRUSH so only
        // the rim is touched. The rim particles read as a subtle frame; when
        // the edit is focused the shader adds a soft glow on top (uFocusRect).
        BorderCol := RGB(
          Byte(Min(255, Integer((ACtl.Color shr 16) and $FF) + 48)),
          Byte(Min(255, Integer((ACtl.Color shr 8) and $FF) + 48)),
          Byte(Min(255, Integer(ACtl.Color and $FF) + 48)));
        Pen := CreatePen(PS_SOLID, 1, BorderCol);
        OldObj := SelectObject(FDIBDC, Pen);
        SelectObject(FDIBDC, GetStockObject(HOLLOW_BRUSH));
        RoundRect(FDIBDC, R.Left, R.Top, R.Right, R.Bottom, CornerRadius * 2, CornerRadius * 2);
        SelectObject(FDIBDC, OldObj);
        DeleteObject(Pen);
      end;
    pctPNG,
    pctNative:
      begin
        // pctPNG: StretchDIBits blits the decoded BGRA bytes into the DIB,
        // scaled to the control bounds.
        // pctNative: an OVERLAY entry - a REAL FMX control captured via
        // PaintTo into BGRA bytes (same memory layout), rendered here with
        // the exact same pipeline. One closed image, no internal style
        // sub-controls.
        if (Length(ACtl.BGRA) >= ACtl.ImgW * ACtl.ImgH * 4) and (ACtl.ImgW > 0) and (ACtl.ImgH > 0) then
        begin
          FillChar(BI, SizeOf(BI), 0);
          BI.bmiHeader.biSize := SizeOf(BI.bmiHeader);
          BI.bmiHeader.biWidth := ACtl.ImgW;
          BI.bmiHeader.biHeight := -ACtl.ImgH;
          BI.bmiHeader.biPlanes := 1;
          BI.bmiHeader.biBitCount := 32;
          BI.bmiHeader.biCompression := BI_RGB;
          StretchDIBits(FDIBDC, R.Left, R.Top, R.Right - R.Left, R.Bottom - R.Top, 0, 0, ACtl.ImgW, ACtl.ImgH, Pointer(ACtl.BGRA), BI, DIB_RGB_COLORS, SRCCOPY);
        end;
      end;
  else
    begin
        // pctLabel: paint ONLY the text. The rectangle stays black,
        // the text is white. The alpha fix below then discards the
        // black background and keeps only the text pixels, so the
        // label becomes a pure text silhouette of particles.
      Br := CreateSolidBrush(RGB(0, 0, 0));
      FillRect(FDIBDC, R, Br);
      DeleteObject(Br);
    end;
  end;

  SetBkMode(FDIBDC, TRANSPARENT);
  SetTextColor(FDIBDC, RGB($FF, $FF, $FF));
  // Sharp TrueType font instead of the bitmap SYSTEM_FONT (which rendered
  // blurry / blocky at every scale - the smeared pixel-mush look). Height
  // proportional to the control height so text fills the button / label;
  // CLEARTYPE_QUALITY for crisp anti-aliased edges; Segoe UI Bold for a
  // clean modern look. Created per call (cheap, and height varies per
  // control) and deleted immediately after to avoid a GDI handle leak.
  FontH := CreateFont(
    -Max(8, Round((R.Bottom - R.Top) * 0.48)),  // negative = character height
    0, 0, 0, FW_BOLD, 0, 0, 0, DEFAULT_CHARSET,
    OUT_TT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
    DEFAULT_PITCH or FF_DONTCARE, 'Segoe UI');
  if FontH <> 0 then
  begin
    OldFont := SelectObject(FDIBDC, FontH);
    // Text layout by type: buttons / labels are centred; edits are
    // left-aligned with a left padding so the caption sits inside the field
    // body. The blinking caret is NOT appended here - it is drawn
    // entirely in the particle compute shader (uCursorRect / uCursorBlink),
    // so the blink never re-renders / re-uploads the edit slot and never
    // resets the mouse-deformation of the edit.
    DrawStr := ACtl.Text;
    DrawFlags := DT_CENTER or DT_VCENTER or DT_SINGLELINE;
    URect := R;
    if ACtl.CtlType = pctEdit then
    begin
      PaddingLeft := Round(12 * ScaleX);
      URect := Rect(R.Left + PaddingLeft, R.Top, R.Right - 2, R.Bottom);
      DrawFlags := DT_LEFT or DT_VCENTER or DT_SINGLELINE;
    end;
    TextLen := Length(DrawStr);
    if TextLen > 0 then
      DrawText(FDIBDC, PChar(DrawStr), TextLen, URect, DrawFlags);
    SelectObject(FDIBDC, OldFont);
    DeleteObject(FontH);
  end;
end;

procedure TFormParticleizer.RebuildLayoutMaskIfNeeded;
var
  SpawnIdx: Integer;
  SpawnList: TSpawnQueue;
  SI: Integer;
  FullRebuild: Boolean;
  LayoutChanged: Boolean;
  SlotStart, SlotCap: Cardinal;
  I, Count: Integer;
  DoOne: Boolean;
  Explode: Boolean;
begin
  FLayoutMaskLock.Enter;
  try
    // Two independent triggers, consumed here:
    //   FSpawnQueue             -> spawn EVERY queued control's slot (swarm in,
    //                              FIFO - several controls may be added / shown
    //                              in one frame, e.g. a fresh TPanel subtree)
    //   FLayoutDirty            -> full rebuild (resize / despawn complete / init)
    //   per-control NeedsRebuild -> in-place update of EVERY flagged control's
    //                                block (text change / focus move / caret),
    //                                read below directly off FControls under
    //                                FControlsLock.
    // FULL REBUILD HAS PRIORITY: if FLayoutDirty is set (e.g. at startup when
    // all controls were just added, or after a resize), every control must be
    // re-rendered into its own block from scratch. A lingering spawn request
    // from the same frame would otherwise only touch one block and leave the
    // rest invisible until the next resize. So when FullRebuild is set we
    // drop the queue and do the full rebuild.
    FullRebuild := FLayoutDirty;
    if FullRebuild then
      SetLength(FSpawnQueue, 0)
    else
    begin
      // Take a FIFO snapshot of the pending spawn requests and empty it.
      SpawnList := Copy(FSpawnQueue, 0, Length(FSpawnQueue));
      SetLength(FSpawnQueue, 0);
    end;
    FLayoutDirty := False;
  finally
    FLayoutMaskLock.Leave;
  end;
  if FDIBDC = 0 then
    Exit;

  if FullRebuild then
    // Full rebuild: the dynamic slot layout is recomputed (one block per
    // control, sized exactly to its own pixel area), the ambient pool is
    // reseeded and every visible control is re-rendered into its block +
    // the whole active prefix uploaded. Used for startup / resize /
    // despawn completion so all controls are visible immediately.
    ReassignParticlesFromMask
  else
  begin
    // In-place update path: render + scan + upload EVERY control flagged
    // NeedsRebuild, each into its OWN fixed pixel block, in the SAME frame.
    // There is no break after one control per frame, so several controls
    // flagged at once (a keystroke in the edit AND its mirrored label, or a
    // whole panel of live-updating controls) rebuild together. The 1:1
    // mapping keeps every pixel's particle index stable: home / color /
    // flags are refreshed per (X, Y) while pos / vel of the running
    // particles are preserved - no scatter, no respawn.
    FControlsLock.Enter;
    try
      Count := Length(FControls);
    finally
      FControlsLock.Leave;
    end;
    for I := 0 to Count - 1 do
    begin
      FControlsLock.Enter;
      try
        DoOne := (I < Length(FControls)) and FControls[I].NeedsRebuild;
        if DoOne then
        begin
          FControls[I].NeedsRebuild := False;
          Explode := FControls[I].ExplodeOnRebuild;
          SlotStart := FControls[I].SlotStart;
          SlotCap := FControls[I].SlotCapacity;
        end;
      finally
        FControlsLock.Leave;
      end;
      if DoOne then
      begin
        RenderAndAssignSlot(I, True, False, Explode);
        UploadSlot(SlotStart, SlotCap);
      end;
    end;

    // Spawn path: a control really appeared (newly created / Visible False ->
    // True). RecomputeSlotLayout first reserves a block for every control
    // that does not have one yet (appended behind the existing blocks, so
    // nothing shifts in the common case) and grows the SSBO when needed.
    // FIRST-TIME allocations count as a layout change too, so the fresh
    // blocks are rendered + uploaded in the SAME frame and in-place updates
    // work from the very first value change on.
    if Length(SpawnList) > 0 then
    begin
      LayoutChanged := RecomputeSlotLayout;
      if LayoutChanged then
      begin
        // The layout moved (new blocks appended / existing blocks resized)
        // or the SSBO was reallocated: re-render EVERY visible control at
        // its block so the CPU mirror matches the layout again, then apply
        // the spawn scatter on top of the queued controls and upload the
        // whole active prefix once.
        FControlsLock.Enter;
        try
          Count := Length(FControls);
        finally
          FControlsLock.Leave;
        end;
        for I := 0 to Count - 1 do
          RenderAndAssignSlot(I, False, False);
        for SI := 0 to High(SpawnList) do
        begin
          SpawnIdx := SpawnList[SI];
          // RenderAndAssignSlot validates the index itself (stale queue
          // entries from AdjustIndicesAfterRemoval become no-ops).
          RenderAndAssignSlot(SpawnIdx, False, True);
        end;
        UploadSSBO;
      end
      else
      begin
        // Layout unchanged: render + scatter ONLY each queued control's
        // block, then upload ONLY that block. FIFO: several queued spawns
        // (e.g. a freshly registered TPanel whose children all became
        // visible in one overlay scan) each get their own swarm-in this
        // frame, one after another.
        for SI := 0 to High(SpawnList) do
        begin
          SpawnIdx := SpawnList[SI];
          // RenderAndAssignSlot validates the index itself (stale queue
          // entries from AdjustIndicesAfterRemoval become no-ops).
          RenderAndAssignSlot(SpawnIdx, False, True);
          FControlsLock.Enter;
          try
            if (SpawnIdx >= 0) and (SpawnIdx < Length(FControls)) then
            begin
              SlotStart := FControls[SpawnIdx].SlotStart;
              SlotCap := FControls[SpawnIdx].SlotCapacity;
            end
            else
              Continue;  // stale entry - next queued spawn
          finally
            FControlsLock.Leave;
          end;
          UploadSlot(SlotStart, SlotCap);
        end;
      end;
    end;
  end;
end;

{==============================================================================
  Particle reassignment

  Every opaque mask pixel becomes one bound particle at that position,
  with the mask pixel's color. The remaining particles are respawned as
  ambient dust.
==============================================================================}
procedure TFormParticleizer.ReassignParticlesFromMask;
var
  I, N: Integer;
begin
  if (FTexWidth <= 0) or (FTexHeight <= 0) then
    Exit;

  // DYNAMIC SSBO LAYOUT with exact per-control blocks (no upper limit):
  //   [0 .. FAmbientCount)                    -> ambient dust pool (1 particle
  //                                              per simulation pixel)
  //   [FBoundStart .. FActiveParticleCount)   -> one block per control, sized
  //                                              EXACTLY SlotW * SlotH
  // RecomputeSlotLayout derives everything from the live control list and
  // grows the SSBO on demand. Each control owns a non-overlapping block of
  // its own pixel area, so a morph / spawn / despawn of ONE control touches
  // ONLY its own block - no particle ever flies between a label, a button
  // and a PNG.
  RecomputeSlotLayout;

  if FAmbientCount > 0 then
    // Full rebuild: reseed the ambient dust pool so stale particles from a
    // removed control or a resize don't linger. Control blocks are written
    // completely by the per-control render pass below.
    SeedAmbientParticles(0, FAmbientCount - 1);

  FControlsLock.Enter;
  try
    N := Length(FControls);
  finally
    FControlsLock.Leave;
  end;

  // Render + assign each control to its own fixed pixel block. Invisible
  // controls get skipped (their block stays zeroed = inactive, ready for a
  // later spawn). RenderAndAssignSlot paints ONLY that one control into the
  // DIB and binds EVERY pixel of the control's rect to the fixed index
  // SlotStart + (Y * SlotW + X) - so every control's mask is isolated and
  // no pixels leak between blocks.
  for I := 0 to N - 1 do
    RenderAndAssignSlot(I, False, False);

  UploadSSBO;
end;

procedure TFormParticleizer.RenderAndAssignSlot(AIndex: Integer; AMorph: Boolean; ASpawn: Boolean; AExplode: Boolean);
var
  Ctl: TParticleControl;
  SlotStart, SlotCap, SlotW, SlotH: Cardinal;
  RectLeft, RectTop, RectW, RectH: Integer;
  X, Y: Integer;
  Idx: Cardinal;
  C: Cardinal;
  CLeft, CTop: Cardinal;           // left / top neighbour pixels (local contrast)
  P: PByte;
  HomeX, HomeY: Single;
  CenterX, CenterY: Single;
  ScaleX, ScaleY: Single;
  SA, SR: Single;                  // pseVortexIn: spiral angle / radius
  CurFlag: Cardinal;
  SharpText: Boolean;              // TCheckBox / TRadioButton: EVERY visible
                                   // pixel is forced to flags = 2 (1x1 sharp)
  Br: HBRUSH;

  // Channel-summed RGB distance of two captured DIB pixels (0x00RRGGBB in
  // the low 24 bits, alpha in the high byte - alpha is IGNORED: the rule is
  // about visible colour change, and a transparent neighbour reads as
  // black). Used by the theme-independent contrast-edge flag scan below.
  function ChannelDist(C1, C2: Cardinal): Integer;
  begin
    Result := Abs(Byte((C1 shr 16) and $FF) - Byte((C2 shr 16) and $FF)) +
              Abs(Byte((C1 shr 8) and $FF) - Byte((C2 shr 8) and $FF)) +
              Abs(Byte(C1 and $FF) - Byte(C2 and $FF));
  end;

begin
  if (FTexWidth <= 0) or (FTexHeight <= 0) or (FDIBDC = 0) then
    Exit;
  // Snapshot the control (UI thread may mutate FControls concurrently).
  FControlsLock.Enter;
  try
    if (AIndex < 0) or (AIndex >= Length(FControls)) then
      Exit;
    Ctl := FControls[AIndex];
  finally
    FControlsLock.Leave;
  end;
  if not Ctl.Visible then
    Exit;
  // Despawning controls keep their CURRENT particles dissolving; re-
  // assigning their block here would reset the fade mid-smoke, so never
  // re-render a control that is dissolving (its block dies with it).
  if Ctl.Despawning then
    Exit;

  // This control's fixed, non-overlapping 1:1 pixel block in the SSBO.
  // SlotW x SlotH equals the control's own pixel area and pixel (X, Y) is
  // bound to SlotStart + (Y * SlotW + X) - permanently, so a live update
  // never moves a particle between pixels.
  SlotStart := Ctl.SlotStart;
  SlotW := Ctl.SlotW;
  SlotH := Ctl.SlotH;
  SlotCap := Ctl.SlotCapacity;
  if (SlotCap = 0) or (SlotW = 0) or (SlotH = 0) then
    Exit;
  if (NativeInt(SlotStart) + NativeInt(SlotCap)) > NativeInt(FAllocatedParticles) then
    Exit;  // block not laid out yet - RecomputeSlotLayout will allocate it

  // Control rect in SIM pixels (bounds are stored in VIEW pixels). The rect
  // must match the block dimensions RecomputeSlotLayout derived; a drifted
  // geometry (the control was resized without a relayout) must not touch
  // the fixed pixel mapping - request the full rebuild instead and exit.
  if FViewWidth > 0 then
    ScaleX := FSimWidth / FViewWidth
  else
    ScaleX := 1.0;
  if FViewHeight > 0 then
    ScaleY := FSimHeight / FViewHeight
  else
    ScaleY := 1.0;
  RectLeft := Round(Ctl.Bounds.Left * ScaleX);
  RectTop := Round(Ctl.Bounds.Top * ScaleY);
  RectW := Max(1, Round(Ctl.Bounds.Right * ScaleX) - RectLeft);
  RectH := Max(1, Round(Ctl.Bounds.Bottom * ScaleY) - RectTop);
  if (Cardinal(RectW) <> SlotW) or (Cardinal(RectH) <> SlotH) then
  begin
    MarkLayoutDirty;
    Exit;
  end;

  // Per-pixel flag is computed inside the scan loop below from LOCAL
  // CONTRAST (theme-independent): a pixel whose channel-summed RGB distance
  // to its LEFT or TOP neighbour exceeds 45 is a sharp edge (text / icon /
  // line / border -> flags=2, the pixel-exact 1x1 splat); every calm pixel
  // - on a white, dark grey, blue or coloured surface, light OR dark theme
  // - is body (flags=1, the gapless 2x2 splat). No fixed RGB threshold is
  // used, so light-on-dark and dark-on-light palettes both classify
  // correctly and no flat area is ever misread as text. The shader's alpha
  // layering still protects the flagged text pixels from the body splat.
  // EXCEPTION (see below): TCheckBox / TRadioButton skip the contrast scan
  // entirely - EVERY one of their visible pixels uses flags = 2.

  // CHECKBOX / RADIO SHARP-TEXT OVERRIDE: TCheckBox and TRadioButton have
  // NO opaque background surface - the white caption, check mark and radio
  // dot sit directly on transparent ground. Their flat inner areas would be
  // classified as calm body pixels (flags = 1, 2x2 splat), which needlessly
  // blows up the glyphs. So for these two classes EVERY visible pixel is
  // forced to flags = 2 (the pixel-exact 1x1 splat) - white text and marks
  // stand exactly as razor sharp as the Memo / TreeView text. The `is`
  // checks read only the live control's class pointer - the same render-
  // thread access TickDespawn already performs on FControls[].Control
  // (virtual pipeline entries have Control = nil -> False, unchanged).
  SharpText := (Ctl.Control is TCheckBox) or (Ctl.Control is TRadioButton);

  // Spawn centre (in UV) for the swarm-formation scatter.
  if (FViewWidth > 0) and (FViewHeight > 0) then
  begin
    CenterX := ((Ctl.Bounds.Left + Ctl.Bounds.Right) * 0.5 * ScaleX) / FTexWidth;
    CenterY := ((Ctl.Bounds.Top + Ctl.Bounds.Bottom) * 0.5 * ScaleY) / FTexHeight;
  end
  else
  begin
    CenterX := 0;
    CenterY := 0;
  end;

  // Render ONLY this control into the DIB: clear to black, paint the control,
  // then fix the alpha (pure black -> transparent, everything else -> opaque).
  // This isolates the control's mask so its pixels land in its own block and
  // nowhere else.
  Br := CreateSolidBrush(RGB(0, 0, 0));
  FillRect(FDIBDC, Rect(0, 0, FTexWidth, FTexHeight), Br);
  DeleteObject(Br);
  RenderControlToCanvas(Ctl, AIndex);
  // PNG-style alpha gate for pctPNG AND pctNative: both carry real source
  // alpha (decoded image bytes / FMX PaintTo output), so the mask uses the
  // alpha channel instead of the pure-black RGB check.
  FixAlphaMask(Ctl.CtlType in [pctPNG, pctNative]);

  // 1:1 pixel scan over the control's OWN rect: pixel (X, Y) of the control
  // maps to the particle SlotStart + (Y * SlotW + X). Pixels with alpha > 10
  // are active particles; pixels with alpha <= 10 keep their index but stay
  // flags = 0 (inactive/invisible), so a live update only flips color and
  // flags per (X, Y) and no particle ever jumps between pixels.
  for Y := 0 to RectH - 1 do
  begin
    for X := 0 to RectW - 1 do
    begin
      Idx := SlotStart + Cardinal(Y) * SlotW + Cardinal(X);
      if Idx >= FAllocatedParticles then
        Exit;
      C := PCardinal(PByte(FDIBBits) + ((RectTop + Y) * FTexWidth + (RectLeft + X)) * 4)^;
      P := @FParticleCPU[Idx * 32];

      // EXACT pixel centres ((X + 0.5) / FTexWidth, (Y + 0.5) / FTexHeight)
      // WITHOUT any sub-pixel jitter: a live update must land every
      // particle exactly on its target pixel, and the liquid-glass post
      // pass (DispatchBlitPass) warps the FINAL image continuously, so no
      // grid-breaking offset is needed to mask splat seams.
        HomeX := (Ctl.Bounds.Left + X + 0.5) / FTexWidth;
        HomeY := (Ctl.Bounds.Top  + Y + 0.5) / FTexHeight;
        CurFlag := 1;
      if ((C and $FF000000) shr 24) > 10 then
      begin
        // Visible pixel: this index is an ACTIVE particle. homePos always
        // tracks the pixel's current position (a moved control glides there
        // via the spring); pos / vel are written only when the particle is
        // seeded - never during an in-place live update.
        PSingle(P + 16)^ := HomeX;
        PSingle(P + 20)^ := HomeY;

        // Per-pixel flag, THEME-INDEPENDENT: classify via LOCAL CONTRAST in
        // the captured bitmap instead of fixed RGB thresholds (the old
        // bright-caption > 240 / dark-glyph < 80 rules assumed a specific
        // palette and misfired on dark or coloured themes). A pixel that
        // differs clearly from its LEFT or TOP neighbour (channel-summed
        // RGB distance > 45) is a sharp edge - glyph / icon / line / border
        // pixels -> flags = 2 (pixel-exact 1x1 splat, written at alpha 1.0
        // with text priority). Every calm pixel - white, dark grey, blue or
        // coloured, on any theme - is body -> flags = 1 (the gapless 2x2
        // splat). Light text on dark bodies, dark text on light bodies,
        // native captures and PNGs all classify correctly without any
        // palette assumption. ALL FOUR OUTER BORDER pixels are forced to
        // flags = 2: the 2x2 body splat always writes px..px+(1,1), so a
        // body pixel on the bottom or right border would otherwise overhang
        // 1 pixel past the control edge (a flickering hairline). With the
        // border on flags = 2 (1x1, no splat) nothing exceeds the block.
        // Neighbours outside the control's own rect (X = 0 / Y = 0 column)
        // read the cleared black DIB background, so the control rim becomes
        // a crisp 1x1 edge instead of a splat bleeding into the
        // neighbouring block.
        // TCheckBox / TRadioButton OVERRIDE (SharpText): white caption +
        // check mark / radio dot on transparent ground - every visible
        // pixel is glyph / mark territory, so ALL of them get the
        // pixel-exact 1x1 splat (flags = 2) and no flat inner area is ever
        // blown up by the 2x2 body splat. Same sharpness as Memo / TreeView
        // text.
        if SharpText then
          CurFlag := 2    // checkbox / radio: EVERY pixel 1x1 pixel-exact
        else
        begin
          if (X > 0) or (RectLeft > 0) then
            CLeft := PCardinal(PByte(FDIBBits) + ((RectTop + Y) * FTexWidth + (RectLeft + X - 1)) * 4)^
          else
            CLeft := 0;      // no pixel to the left: compare vs black
          if (Y > 0) or (RectTop > 0) then
            CTop := PCardinal(PByte(FDIBBits) + ((RectTop + Y - 1) * FTexWidth + (RectLeft + X)) * 4)^
          else
            CTop := 0;       // no pixel above: compare vs black
          if (Ctl.Control is TCustomGrid) and
             ((ChannelDist(C, CLeft) > 16) or (ChannelDist(C, CTop) > 16)) then
          begin
            CurFlag := 2;    // fine grid lines: pixel-exact 1x1
            if ((C and $FF) > 190) and (((C shr 8) and $FF) > 190) and (((C shr 16) and $FF) > 190) then
              C := $FFB0B8C0; // light-grey grid lines, slightly dimmed
          end
          else if (X = RectW - 1) or (Y = RectH - 1) or
             (ChannelDist(C, CLeft) > 45) or (ChannelDist(C, CTop) > 45) then
            CurFlag := 2     // contrast edge / outer border: text / icon / line - 1x1 sharp
          else
            CurFlag := 1;    // calm area (any colour / theme): gapless 2x2
        end;


        if ASpawn then
        begin
          // The control really appeared: scatter the active particles per the
          // configured spawn effect; the spring-damper then pulls them home.
          case FSpawnEffect of
            pseImplode:
              begin
                PSingle(P + 0)^ := CenterX + (Random - 0.5) * 0.6;
                PSingle(P + 4)^ := CenterY + (Random - 0.5) * 0.6;
                PSingle(P + 8)^ := (CenterX - PSingle(P + 0)^) * 0.8;
                PSingle(P + 12)^ := (CenterY - PSingle(P + 4)^) * 0.8;
              end;
            pseRiseUp:
              begin
                PSingle(P + 0)^ := HomeX + (Random - 0.5) * 0.02;
                PSingle(P + 4)^ := CenterY + 0.25 + (Random - 0.5) * 0.05;
                PSingle(P + 8)^ := 0;
                PSingle(P + 12)^ := -0.15 - (Random) * 0.1;
              end;
            pseInstant:
              begin
                PSingle(P + 0)^ := HomeX;
                PSingle(P + 4)^ := HomeY;
                PSingle(P + 8)^ := 0;
                PSingle(P + 12)^ := 0;
              end;
            pseVortexIn:
              begin
                // Spiral in: the particle starts on a circle around the
                // control centre with a tangential + inward velocity, so the
                // whole control spins into place like a whirlpool.
                SA := Random * 2 * Pi;
                SR := 0.06 + Random * 0.10;
                PSingle(P + 0)^ := CenterX + Cos(SA) * SR;
                PSingle(P + 4)^ := CenterY + Sin(SA) * SR;
                PSingle(P + 8)^ := -Sin(SA) * 0.28 - Cos(SA) * 0.12;
                PSingle(P + 12)^ := Cos(SA) * 0.28 - Sin(SA) * 0.12;
              end;
          else { pseSwarmIn }
            begin
              PSingle(P + 0)^ := CenterX + (Random - 0.5) * 0.15;
              PSingle(P + 4)^ := CenterY + (Random - 0.5) * 0.15;
              PSingle(P + 8)^ := (Random - 0.5) * 0.22;
              PSingle(P + 12)^ := (Random - 0.5) * 0.22;
            end;
          end;
        end
        else
        begin
          // Non-spawn assignment (full rebuild AND in-place live update:
          // TrackBar drag / progress fill / typing): seed pos exactly at
          // home with zero velocity. The CPU mirror still holds the STALE
          // spawn-scatter coordinates (the GPU simulates pos, the CPU never
          // sees it back), so uploading pos/vel untouched would snap the
          // whole control back into its old cloud. Home-seeding makes
          // UploadSlot land every particle exactly on its clean target
          // pixel; the spring keeps it there.
          PSingle(P + 0)^ := HomeX;
          PSingle(P + 4)^ := HomeY;
          PSingle(P + 8)^ := 0;
          PSingle(P + 12)^ := 0;
        end;

        // Colour: mask pixel is already 0xAARRGGBB (alpha fix set $FF). Copy
        // directly - NO R/B swap (the shader's unpackCol expects this layout).
        PCardinal(P + 24)^ := C;
        PCardinal(P + 28)^ := CurFlag;   // 1 = body (2x2 splat), 2 = text (1x1)
      end
      else
      begin
        // Inactive pixel (alpha <= 10): the index stays reserved for THIS
        // pixel but the particle is switched off (flags = 0). It is seeded
        // at home with zero velocity so a later activation (value grows /
        // text typed) starts exactly in place - and so the CPU mirror keeps
        // the pos = home invariant (no stale scatter coordinates can ever
        // be re-uploaded by UploadSlot).
        PCardinal(P + 28)^ := 0;
        PSingle(P + 0)^ := HomeX;
        PSingle(P + 4)^ := HomeY;
        PSingle(P + 8)^ := 0;
        PSingle(P + 12)^ := 0;
      end;
    end;
  end;
end;

{==============================================================================
  Real-control overlay: registration + scan (UI thread)
==============================================================================}
procedure TFormParticleizer.AddOverlayContainer(AControl: TControl);
var
  I: Integer;
begin
  // Remember a layout container for the child auto-scan. UI-thread only
  // (register / unregister / scan all run there) - no lock needed.
  // Dedup by object identity.
  if AControl = nil then
    Exit;
  for I := 0 to High(FOverlayContainers) do
    if FOverlayContainers[I] = AControl then
      Exit;
  SetLength(FOverlayContainers, Length(FOverlayContainers) + 1);
  FOverlayContainers[High(FOverlayContainers)] := AControl;
end;

procedure TFormParticleizer.CollectNewOverlayChildren;
var
  I: Integer;
  Root: TFmxObject;
begin
  // Caller holds FControlsLock (entries are appended below). Purge
  // containers that are being destroyed, then register every not-yet-
  // mirrored control found under the registered containers AND under the
  // parent form: the recursive auto-scan walks the whole form tree on every
  // pass, so newly created containers join the recursion set, new leaves
  // become entries and everything spawns like any newly created control -
  // nothing on the form is forgotten.
  for I := High(FOverlayContainers) downto 0 do
    if (FOverlayContainers[I] = nil) or
       (csDestroying in FOverlayContainers[I].ComponentState) then
    begin
      FOverlayContainers[I] := FOverlayContainers[High(FOverlayContainers)];
      SetLength(FOverlayContainers, Length(FOverlayContainers) - 1);
    end;
  for I := 0 to High(FOverlayContainers) do
    CollectChildrenRecursive(FOverlayContainers[I]);
  // Whole-form sweep: walk up to the root object (the parent form) and
  // recurse through its entire visual tree. The overlay itself and unnamed
  // internal style objects are skipped inside CollectChildrenRecursive.
  Root := Self;
  while Root.Parent <> nil do
    Root := Root.Parent;
  if Root is TControl then
    CollectChildrenRecursive(TControl(Root));
end;

procedure TFormParticleizer.CollectChildrenRecursive(AContainer: TControl);
var
  I: Integer;
  C: TControl;
begin
  // Recursion gated by the container whitelist: recurse only over
  // TControl.Controls of real layout containers. Layout containers join
  // the auto-scan set; every other child becomes ONE closed PaintTo entry -
  // the internal style children of TButton / TTrackBar / TProgressBar /
  // TMemo / TEdit are never descended into.
  if (AContainer = nil) or (csDestroying in AContainer.ComponentState) then
    Exit;
  for I := 0 to AContainer.ControlsCount - 1 do
  begin
    C := AContainer.Controls[I];
    if C = nil then
      Continue;
    if C = Self then
      Continue;                        // never mirror the overlay itself
    if IsLayoutContainerClass(C) then
    begin
      AddOverlayContainer(C);          // nested containers join the auto-scan too
      CollectChildrenRecursive(C);
    end
    else if C.Name <> '' then
      RegisterOverlayEntry(C);         // named leaf -> ONE closed entry (dedup inside)
    // Unnamed leaves are internal style objects and stay unmirrored.
  end;
end;

function TFormParticleizer.RegisterOverlayControl(AControl: TControl; ARecursive: Boolean): Integer;
var
  I: Integer;
begin
  Result := -1;
  if (AControl = nil) or (csDestroying in ComponentState) then
    Exit;
  // Start the UI-thread scan loop on first use (hidden message window +
  // WM_TIMER). No-op on later calls.
  EnsureOverlayWindow;

  // Closed multi-item controls (TCustomTreeView / TCustomGrid /
  // TCustomListBox derive from TCustomScrollBox!) must NOT be treated as
  // layout containers: rasterize each of them as ONE closed control.
  if (AControl is TCustomTreeView) or (AControl is TCustomGrid) or
     (AControl is TCustomListBox) then
  begin
    Result := RegisterOverlayEntry(AControl);
    Exit;
  end;

  if IsLayoutContainerClass(AControl) then
  begin
    // Containers are pure recursion gates (no duplicate style sub-controls):
    // they get NO own entry - their children become the overlay entries.
    // Registered containers are remembered so children added at runtime
    // are auto-registered by the scan and spawn too.
    if ARecursive then
    begin
      AddOverlayContainer(AControl);
      for I := 0 to AControl.ControlsCount - 1 do
        RegisterOverlayControl(AControl.Controls[I], True);
    end;
    Exit;
  end;
  // Leaf control: ONE closed entry, rasterized as a whole via PaintTo -
  // the internal style children of TButton / TTrackBar / TProgressBar /
  // TMemo / TEdit are never scanned separately.
  Result := RegisterOverlayEntry(AControl);
end;

procedure TFormParticleizer.UnregisterOverlayControl(AControl: TControl);
var
  I: Integer;
begin
  if AControl = nil then
    Exit;
  // Drop the container registration (UI-thread list, no lock) - including
  // nested containers inside the unregistered subtree, so the scan stops
  // auto-registering their children.
  for I := High(FOverlayContainers) downto 0 do
    if IsSameOrChildOf(FOverlayContainers[I], AControl) then
    begin
      FOverlayContainers[I] := FOverlayContainers[High(FOverlayContainers)];
      SetLength(FOverlayContainers, Length(FOverlayContainers) - 1);
    end;
  // Dissolve the control's entry - and every mirrored descendant's - with
  // the normal despawn smoke. When the fade completes, TickDespawn RETIRES
  // the entries (kept dormant in FControls, own particle block zeroed - no
  // layout rebuild) as long as the FMX control still exists; entries whose
  // control is being destroyed are removed for real. NOTE: the whole-form
  // auto-scan mirrors every visible control anyway, so an unregistered leaf
  // becomes dormant only while it stays hidden.
  FControlsLock.Enter;
  try
    for I := High(FControls) downto 0 do
      if (FControls[I].Control <> nil) and
         IsSameOrChildOf(FControls[I].Control, AControl) then
      begin
        if not FControls[I].Despawning then
          TryArmDespawnSlot(I);
        FControls[I].Visible := False;
        FControls[I].PrevEffVisible := False;
      end;
  finally
    FControlsLock.Leave;
  end;
end;

function TFormParticleizer.RegisterOverlayEntry(AControl: TControl): Integer;
var
  Ctl: TParticleControl;
begin
  Result := -1;
  if AControl = nil then
    Exit;
  if FindOverlayIndex(AControl) >= 0 then
    Exit;  // already mirrored
  FillChar(Ctl, SizeOf(Ctl), 0);
  Ctl.Name := AControl.Name;
  if Ctl.Name = '' then
    Ctl.Name := AControl.ClassName;  // unnamed controls fall back to the class name
  Ctl.CtlType := pctNative;
  Ctl.Text := '';
  Ctl.Color := $FFFFFFFF;
  Ctl.Control := AControl;
  Ctl.IsOverlay := True;
  Ctl.Bounds := OverlayHostLocalRect(AControl);
  // Visible := False + PrevEffVisible := False: the first scan sees the
  // False->True edge (if the control is effectively visible) and spawns it
  // with the configured spawn effect - a freshly registered control behaves
  // exactly like one that just became visible.
  Ctl.Visible := False;
  Ctl.PrevEffVisible := False;
  FControlsLock.Enter;
  try
    Result := Length(FControls);
    SetLength(FControls, Result + 1);
    FControls[Result] := Ctl;
  finally
    FControlsLock.Leave;
  end;
end;

function TFormParticleizer.FindOverlayIndex(AControl: TControl): Integer;
var
  I: Integer;
begin
  // FControls index of the entry mirroring AControl, or -1. Takes
  // FControlsLock itself (Windows critical sections are reentrant, so
  // callers that already hold the lock stay safe).
  Result := -1;
  if AControl = nil then
    Exit;
  FControlsLock.Enter;
  try
    for I := 0 to High(FControls) do
      if FControls[I].Control = AControl then
      begin
        Result := I;
        Break;
      end;
  finally
    FControlsLock.Leave;
  end;
end;

{$Q-}{$R-}
procedure TFormParticleizer.ScanOverlayControls;
var
  I, Idx: Integer;
  ACtl: TControl;
  EffVis: Boolean;
  NewHash: Cardinal;
  Tick: Cardinal;
  Work: array of TOverlayWorkItem;
  SpawnObjs: array of TControl;
  Pt: TPoint;
  LocalPt: TPointF;
  LDown: Boolean;
begin
 if csDestroying in ComponentState then
    Exit;

  // Immediate input observer (UI thread, ref-counted unit-level
  // WH_GETMESSAGE hook): every click / left-button drag move / wheel /
  // key event posts OVERLAY_FORCE_MSG to the overlay window so the
  // control under the cursor + the focused control are re-captured in
  // the SAME frame instead of waiting for this throttled hash scan.
  // Idempotent; the hook only ever fires on this thread.
  EnsureInputHook;

  if GetCursorPos(Pt) then
  begin
    LocalPt := ScreenToLocal(PointF(Pt.X, Pt.Y));
    if (LocalPt.X >= 0) and (LocalPt.Y >= 0) and (LocalPt.X <= Width) and (LocalPt.Y <= Height) then
    begin
      MouseMove([], LocalPt.X, LocalPt.Y);
      LDown := (GetAsyncKeyState(VK_LBUTTON) and $8000) <> 0;
      if LDown and not FWasMouseDown then
        MouseDown(TMouseButton.mbLeft, [], LocalPt.X, LocalPt.Y);
      FWasMouseDown := LDown;
    end;
  end;

  Tick := GetTickCount;
  SetLength(Work, 0);
  SetLength(SpawnObjs, 0);

  // ---------- Phase 1: classify (fast, under FControlsLock) ----------
  FControlsLock.Enter;
  try
    // Auto-register controls that were created at runtime under registered
    // containers - they spawn like any newly created control.
    CollectNewOverlayChildren;

    for I := 0 to High(FControls) do
    begin
      ACtl := FControls[I].Control;
      if ACtl = nil then
        Continue;  // classic virtual control - not overlay-managed

      if csDestroying in ACtl.ComponentState then
      begin
        // The real control is being destroyed: dissolve its slot like a
        // normal hide. TickDespawn removes the entry cleanly when the fade
        // completes. All slots busy? Then retry on the next scan.
        if not FControls[I].Despawning then
          TryArmDespawnSlot(I);
        Continue;
      end;

      EffVis := IsEffectivelyVisible(ACtl);

      if (not EffVis) and FControls[I].Visible and (not FControls[I].Despawning) then
      begin
        // ---------- Visible True -> False ----------
        // The slot switches to despawn mode IMMEDIATELY (smoke cloud /
        // dissolve per FDespawnEffect). PrevEffVisible is only consumed on
        // a SUCCESSFUL arm so a busy-slot retry happens on the next scan.
        if TryArmDespawnSlot(I) then
        begin
          FControls[I].PrevEffVisible := False;
          FControls[I].Visible := False;
        end;
        Continue;
      end;

      if EffVis <> FControls[I].PrevEffVisible then
      begin
        // ---------- Visible False -> True ----------
        // One PaintTo snapshot (taken in phase 2 with temporary
        // Opacity := 1.0), then the underlying control is hidden again
        // (Opacity only), then the spawn effect runs (default pseSwarmIn).
        // A despawn running in parallel is cancelled - the control came
        // back mid-fade.
        FControls[I].PrevEffVisible := True;
        if FControls[I].Despawning then
          CancelDespawnForIndex(I);
        FControls[I].Visible := True;
        SetLength(Work, Length(Work) + 1);
        Work[High(Work)].CtrlObj := ACtl;
        Work[High(Work)].Hash := OverlayStateHash(ACtl, True);
        Work[High(Work)].Spawn := True;
      end
      else if EffVis and (not FControls[I].Despawning) then
      begin
        // ---------- Steady visible state: hash-based re-capture ----------
        // The hash covers position, size, visibility, text + the extended
        // standard-control values (trackbar / progress Value, memo text +
        // scroll). A change means the control LOOKS different -> re-capture.
        // Throttled to one PaintTo per OVERLAY_CAPTURE_THROTTLE_MS per
        // CONTROL so dragging a TTrackBar stays smooth -
        // the particle simulation is NOT throttled and keeps running at
        // full FPS while the UI thread re-rasterizes. When throttled, the
        // old hash is KEPT so the next scan retries the capture.
        NewHash := OverlayStateHash(ACtl, EffVis);
        if NewHash <> FControls[I].LastStateHash then
        begin
          if (Tick - FControls[I].LastCaptureTick) >= OVERLAY_CAPTURE_THROTTLE_MS then
          begin
            SetLength(Work, Length(Work) + 1);
            Work[High(Work)].CtrlObj := ACtl;
            Work[High(Work)].Hash := NewHash;
            Work[High(Work)].Spawn := False;
          end;
        end;
      end;
    end;
  finally
    FControlsLock.Leave;
  end;

  // ---------- Phase 2: PaintTo captures (NO locks held!) ----------
  // PaintTo can take milliseconds; doing it under FControlsLock would stall
  // the render thread every frame. The render thread keeps simulating at
  // full speed while the UI thread rasterizes.
  for I := 0 to High(Work) do
    Work[I].OK := CaptureOverlayControlBGRA(Work[I].CtrlObj, Work[I].BGRA,
      Work[I].W, Work[I].H);

  // ---------- Phase 3: apply (FControlsLock) ----------
  // Indices are re-found BY OBJECT: a despawn may have completed on the
  // render thread meanwhile and shifted FControls.
  FControlsLock.Enter;
  try
    for I := 0 to High(Work) do
    begin
      if not Work[I].OK then
        Continue;
      Idx := FindOverlayIndex(Work[I].CtrlObj);
      if Idx < 0 then
        Continue;  // unregistered / removed while capturing
      FControls[Idx].BGRA := Work[I].BGRA;
      FControls[Idx].ImgW := Work[I].W;
      FControls[Idx].ImgH := Work[I].H;
      // Bounds are recomputed NOW (not from the classify pass) so the mask
      // lands on the freshest position; a control dragged during the
      // capture is corrected by the next scan via its changed hash.
      FControls[Idx].Bounds := OverlayHostLocalRect(Work[I].CtrlObj);
      FControls[Idx].LastStateHash := Work[I].Hash;
      FControls[Idx].LastCaptureTick := GetTickCount;
      if Work[I].Spawn then
      begin
        // Deferred to phase 4: the spawn queue lives under FLayoutMaskLock
        // and the documented lock order forbids taking it while holding
        // FControlsLock.
        SetLength(SpawnObjs, Length(SpawnObjs) + 1);
        SpawnObjs[High(SpawnObjs)] := Work[I].CtrlObj;
      end
      else
      begin
        // Appearance changed (value / text / scroll / size): GENTLE morph -
        // bound particles glide to their new homes, no scatter explosion.
        FControls[Idx].NeedsRebuild := True;
        FControls[Idx].ExplodeOnRebuild := False;
      end;
    end;
  finally
    FControlsLock.Leave;
  end;

  // ---------- Phase 4: spawn requests ----------
  for I := 0 to High(SpawnObjs) do
  begin
    // Re-find the index (despawns may have shifted FControls in between),
    // then queue OUTSIDE FControlsLock (lock ordering discipline).
    FControlsLock.Enter;
    try
      Idx := FindOverlayIndex(SpawnObjs[I]);
    finally
      FControlsLock.Leave;
    end;
    if Idx >= 0 then
      QueueSpawn(Idx);
  end;
end;
{$Q+}{$R+}

{==============================================================================
  Mouse hit tests (helpers shared by MouseDown / MouseMove)
==============================================================================}
function TFormParticleizer.HitTestButton(AX, AY: Integer): Integer;
var
  I: Integer;
begin
  Result := -1;
  FControlsLock.Enter;
  try
    for I := High(FControls) downto 0 do
    begin
      if FControls[I].Visible and (not FControls[I].Despawning) and
         FControls[I].Bounds.Contains(Point(AX, AY)) then
        Exit(I);
    end;
  finally
    FControlsLock.Leave;
  end;
end;



function TFormParticleizer.HitTestEditable(X, Y: Integer): Integer;
var
  I: Integer;
  Ctl: TParticleControl;
begin
  Result := -1;
  // Iterate topmost-first (last added paints on top) so overlapping edits
  // resolve to the visually-front one.
  FControlsLock.Enter;
  try
    for I := High(FControls) downto 0 do
    begin
      Ctl := FControls[I];
      if (Ctl.CtlType = pctEdit) and Ctl.Visible and not Ctl.Despawning and Ctl.Bounds.Contains(Point(X, Y)) then
      begin
        Result := I;
        Exit;
      end;
    end;
  finally
    FControlsLock.Leave;
  end;
end;

function TFormParticleizer.TryArmDespawnSlot(AIdx: Integer): Boolean;
var
  S: Integer;
begin
  // Caller MUST hold FControlsLock. Arms a despawn slot WITHOUT any
  // completion fallback (used by the overlay scan, which runs inside an
  // index loop - completing a control here would shift FControls mid-
  // iteration). Returns False when all slots are busy; the scan simply
  // retries on the next pass.
  Result := False;
  if (AIdx < 0) or (AIdx >= Length(FControls)) then
    Exit;
  if FControls[AIdx].Despawning then
    Exit(True);  // already dissolving - nothing left to arm
  for S := 0 to MAX_DESPAWN_SLOTS - 1 do
    if not FDespawnSlots[S].Active then
    begin
      FDespawnSlots[S].Active := True;
      FDespawnSlots[S].ControlIdx := AIdx;
      FDespawnSlots[S].Timer := DESPAWN_DURATION;
      FControls[AIdx].Despawning := True;
      FControls[AIdx].DespawnTimer := DESPAWN_DURATION;
      Exit(True);
    end;
end;

procedure TFormParticleizer.CancelDespawnForIndex(AIdx: Integer);
var
  S: Integer;
begin
  // Caller MUST hold FControlsLock. Frees the despawn slot of a control
  // that became visible again mid-fade (overlay False->True edge) so its
  // particles re-bind and swarm in instead of dissolving.
  if (AIdx < 0) or (AIdx >= Length(FControls)) then
    Exit;
  for S := 0 to MAX_DESPAWN_SLOTS - 1 do
    if FDespawnSlots[S].Active and (FDespawnSlots[S].ControlIdx = AIdx) then
    begin
      FDespawnSlots[S].Active := False;
      FDespawnSlots[S].ControlIdx := -1;
      Break;
    end;
  FControls[AIdx].Despawning := False;
  FControls[AIdx].DespawnTimer := 0;
end;

procedure TFormParticleizer.CompleteDespawnAt(ARemoveIdx: Integer);
var
  I, S: Integer;
begin
  // Caller MUST hold FControlsLock. Removes FControls[ARemoveIdx] from the
  // array (shifting successors down) and fixes every despawn slot index:
  // the slot that owned the removed control is deactivated, the ones after
  // it are decremented. The caller is responsible for calling
  // AdjustIndicesAfterRemoval + MarkLayoutDirty AFTER releasing the lock
  // (to respect lock ordering with FLayoutMaskLock / FMouseLock).
  if (ARemoveIdx < 0) or (ARemoveIdx >= Length(FControls)) then
    Exit;
  for I := ARemoveIdx to Length(FControls) - 2 do
    FControls[I] := FControls[I + 1];
  SetLength(FControls, Length(FControls) - 1);
  for S := 0 to MAX_DESPAWN_SLOTS - 1 do
    if FDespawnSlots[S].Active then
    begin
      if FDespawnSlots[S].ControlIdx = ARemoveIdx then
      begin
        FDespawnSlots[S].Active := False;
        FDespawnSlots[S].ControlIdx := -1;
      end
      else if FDespawnSlots[S].ControlIdx > ARemoveIdx then
        Dec(FDespawnSlots[S].ControlIdx);
    end;
end;

procedure TFormParticleizer.AdjustIndicesAfterRemoval(ARemoveIdx: Integer);
var
  S: Integer;
begin
  // Called AFTER FControlsLock was released. A control was removed at
  // ARemoveIdx and successors shifted down by one: fix the mouse-state
  // indices (hover / edit focus) under FMouseLock and the pending spawn
  // queue under FLayoutMaskLock so no stale index points at the wrong
  // control (stale-IDs protection).
  if ARemoveIdx < 0 then
    Exit;
  FMouseLock.Enter;
  try
    if FFocusedIndex = ARemoveIdx then
      FFocusedIndex := -1        // the focused control is gone
    else if FFocusedIndex > ARemoveIdx then
      Dec(FFocusedIndex);        // successor shifted into its place
    if FHoveredIndex = ARemoveIdx then
      FHoveredIndex := -1
    else if FHoveredIndex > ARemoveIdx then
      Dec(FHoveredIndex);
  finally
    FMouseLock.Leave;
  end;
  FLayoutMaskLock.Enter;
  try
    for S := 0 to High(FSpawnQueue) do
    begin
      if FSpawnQueue[S] = ARemoveIdx then
        FSpawnQueue[S] := -1     // request is void - the control is gone
      else if FSpawnQueue[S] > ARemoveIdx then
        Dec(FSpawnQueue[S]);
    end;
  finally
    FLayoutMaskLock.Leave;
  end;
end;

procedure TFormParticleizer.TickDespawn(DeltaTime: Double);
var
  S, Idx, K: Integer;
  RemovedList: array of Integer;
  ClearStart, ClearCap: array of Cardinal;
  P: PByte;
  PI: Cardinal;
  NeedRebuild: Boolean;
begin
  // Called from RenderEffect each frame (render thread). Counts down ALL
  // active despawn timers (multi-despawn: a hidden TPanel dissolves all of
  // its children in the same window).
  //
  // OVERLAY entries (IsOverlay = True, FMX control still alive) are NEVER
  // removed from FControls here and MarkLayoutDirty is NEVER called for
  // them: when the fade completes the entry is only RETIRED - Despawning :=
  // False, Visible := False, PrevEffVisible := False - and the particles of
  // ITS OWN block alone are zeroed (flags = 0 + one UploadSlot). The rest
  // of the screen and the ambient background stay 100 % untouched (no
  // re-seed, no reassign -> no strobe flash). Showing the control again
  // takes the normal False->True spawn edge in the SAME reserved block -
  // no relayout, no re-registration.
  //
  // Virtual controls (Add* API) and entries whose FMX control is being
  // destroyed (csDestroying - keeping those would leave a dangling
  // reference) are still removed for real: the app must re-add them, so
  // reclaiming their particles via a full reassign is correct.
  //
  // Removals are collected and completed AFTER the countdown loop because
  // CompleteDespawnAt shifts FControls indices. AdjustIndicesAfterRemoval +
  // MarkLayoutDirty run OUTSIDE the FControlsLock to avoid lock-ordering
  // deadlocks (RebuildLayoutMaskIfNeeded acquires FLayoutMaskLock first,
  // then FControlsLock).
  NeedRebuild := False;
  SetLength(RemovedList, 0);
  SetLength(ClearStart, 0);
  SetLength(ClearCap, 0);
  FControlsLock.Enter;
  try
    // Pass 1: count down every active slot.
    for S := 0 to MAX_DESPAWN_SLOTS - 1 do
      if FDespawnSlots[S].Active then
        FDespawnSlots[S].Timer := FDespawnSlots[S].Timer - Single(DeltaTime);
    // Pass 2: complete expired slots (ascending order). A slot may already
    // have been deactivated by an earlier completion this pass - re-check.
    for S := 0 to MAX_DESPAWN_SLOTS - 1 do
      if FDespawnSlots[S].Active and (FDespawnSlots[S].Timer <= 0) then
      begin
        Idx := FDespawnSlots[S].ControlIdx;
        if (Idx >= 0) and (Idx < Length(FControls)) then
        begin
          if FControls[Idx].IsOverlay and (FControls[Idx].Control <> nil) and
             (not (csDestroying in FControls[Idx].Control.ComponentState)) then
          begin
            // Retire the entry: deactivate the despawn slot, mark the entry
            // dormant (the next scan sees PrevEffVisible = False and spawns
            // it again on the False->True edge) and remember the slot range
            // so its particles are zeroed after the lock is released.
            FDespawnSlots[S].Active := False;
            FDespawnSlots[S].ControlIdx := -1;
            FControls[Idx].Despawning := False;
            FControls[Idx].DespawnTimer := 0;
            FControls[Idx].Visible := False;
            FControls[Idx].PrevEffVisible := False;
            SetLength(ClearStart, Length(ClearStart) + 1);
            SetLength(ClearCap, Length(ClearCap) + 1);
            ClearStart[High(ClearStart)] := FControls[Idx].SlotStart;
            ClearCap[High(ClearCap)] := FControls[Idx].SlotCapacity;
          end
          else
          begin
            CompleteDespawnAt(Idx);
            SetLength(RemovedList, Length(RemovedList) + 1);
            RemovedList[High(RemovedList)] := Idx;
          end;
        end
        else
        begin
          // Stale slot (index out of range): just drop it.
          FDespawnSlots[S].Active := False;
          FDespawnSlots[S].ControlIdx := -1;
        end;
      end;
    NeedRebuild := Length(RemovedList) > 0;
  finally
    FControlsLock.Leave;
  end;
  // Zero ONLY the retired overlay entries' own particle blocks: flags = 0
  // makes every particle in the block invisible + unsimulated (their
  // indices sit beyond the ambient pool, so the shader's ambient gate skips
  // them). No other block, no ambient dust, nothing else is touched - the
  // screen keeps running without a single frame of disturbance.
  for K := 0 to High(ClearStart) do
    if ClearCap[K] > 0 then
    begin
      for PI := 0 to ClearCap[K] - 1 do
      begin
        if (ClearStart[K] + PI) >= FAllocatedParticles then
          Break;
        P := @FParticleCPU[(ClearStart[K] + PI) * 32];
        PCardinal(P + 28)^ := 0;          // flags = 0: off + gated
      end;
      UploadSlot(ClearStart[K], ClearCap[K]);
    end;
  // Fix the stale indices for every real removal, in removal order - the
  // calls compose correctly (each shift is applied to the already-shifted
  // state).
  for K := 0 to High(RemovedList) do
    AdjustIndicesAfterRemoval(RemovedList[K]);
  if NeedRebuild then
    MarkLayoutDirty;
end;

{==============================================================================
  Real-control overlay (UI thread)

  Mirrors REAL FMX controls into the particle field. The scan runs on the
  UI thread via WM_TIMER on a hidden message-only window (PaintTo must run
  there); the render thread only ever sees the usual FControls records.

  Visibility logic (strict Visible vs. Opacity separation):
    - The application's Control.Visible is the SIGNAL channel: the scan
      detects True->False / False->True edges via IsEffectivelyVisible over
      the WHOLE parent chain and reacts with despawn (smoke) / spawn
      (snapshot + swarm in).
    - Control.Opacity is the overlay's own HIDE mechanism: after each
      snapshot the underlying control is dimmed to 0.001 (only when
      HideUnderlyingControls = True). Visible is never touched here.
==============================================================================}
function TFormParticleizer.IsEffectivelyVisible(AControl: TControl): Boolean;
var
  C: TFmxObject;
begin
  // Walk the ENTIRE parent chain: the control itself AND every ancestor
  // must have Visible = True. When a TPanel is hidden, every child reports
  // EffectiveVisible = False on the next scan and dissolves SIMULTANEOUSLY
  // (multi-despawn slots -> one shared smoke cloud).
  C := AControl;
  while C <> nil do
  begin
    if (C is TControl) and (not TControl(C).Visible) then
      Exit(False);
    C := C.Parent;
  end;
  Result := True;
end;

function TFormParticleizer.IsLayoutContainerClass(AControl: TControl): Boolean;
begin
  // Whitelist of REAL layout containers the overlay recurses into.
  // IMPORTANT: TMemo derives from TScrollBox in FMX, so the TScrollBox
  // check alone would recurse into the memo's internal style children
  // (scroll bars etc.) - exclude it explicitly. Standard controls like
  // TButton / TTrackBar / TProgressBar / TMemo / TEdit are never
  // containers: they are captured as ONE closed PaintTo control.
  if AControl is TCustomMemo then
    Exit(False);
  Result := (AControl is TPanel) or (AControl is TLayout) or
    (AControl is TGroupBox) or (AControl is TTabControl) or (AControl is TTabItem) or
    (AControl is TScrollBox);
end;

function TFormParticleizer.IsSameOrChildOf(AControl, ARoot: TControl): Boolean;
var
  P: TFmxObject;
begin
  // True if AControl is ARoot itself or sits anywhere inside ARoot's
  // subtree (Parent-chain walk).
  if AControl = ARoot then
    Exit(True);
  P := AControl.Parent;
  while P <> nil do
  begin
    if P = ARoot then
      Exit(True);
    P := P.Parent;
  end;
  Result := False;
end;

{$Q-}{$R-}
function TFormParticleizer.OverlayStateHash(AControl: TControl; AEffectiveVisible: Boolean): Cardinal;
var
  S: string;
  I: Integer;
  Grid: TCustomGrid;
  StrGrid: TStringGrid;
  RowH: Single;
  VP: TPointF;
  R0, R1, Cnt, R, CIdx: Integer;
begin
  // FNV-1a over a compact state descriptor. Included: position, size,
  // (effective) visibility and text - EXTENDED for standard controls:
  //   TCustomTrack (TTrackBar) / TProgressBar -> Value rounded to 1 decimal
  //   (continuous dragging stays smooth, float noise does not churn),
  //   TMemo -> Lines.Text + ViewportPosition (scroll position, 1 decimal)
  //   + SelStart / SelLength (text selection - every mark change flips the
  //   hash at once so the blue selection is re-captured immediately),
  //   TCheckBox / TRadioButton -> IsChecked (checked BEFORE the generic
  //   TTextControl branch: both carry a caption, but the caption alone says
  //   nothing about the check state - a click must flip the hash at once),
  //   TStringGrid / TCustomGrid -> selected cell (Row / Col), ViewportPosition
  //   (1 decimal) and, for TStringGrid, the text of the cells inside the
  //   visible row window (Cells[C, R], bounded) - row clicks, scrolling and
  //   cell edits all change the hash immediately,
  //   TCustomScrollBox -> ViewportPosition (scrolling content / scrollbars).
  // The text is length-prefixed so arbitrary content cannot collide with
  // the field separators.
  S := IntToStr(Round(AControl.BoundsRect.Left)) + ',' +
       IntToStr(Round(AControl.BoundsRect.Top)) + ',' +
       IntToStr(Round(AControl.BoundsRect.Right)) + ',' +
       IntToStr(Round(AControl.BoundsRect.Bottom)) + ',' +
       IntToStr(Ord(AEffectiveVisible));
  if AControl is TCustomTrack then
    S := S + '|' + IntToStr(Length(FormatFloat('0.0', TCustomTrack(AControl).Value))) + '|' +
      FormatFloat('0.0', TCustomTrack(AControl).Value)
  else if AControl is TProgressBar then
    S := S + '|' + IntToStr(Length(FormatFloat('0.0', TProgressBar(AControl).Value))) + '|' +
      FormatFloat('0.0', TProgressBar(AControl).Value)
  else if AControl is TMemo then
    S := S + '|' + IntToStr(Length(TMemo(AControl).Lines.Text)) + '|' +
      TMemo(AControl).Lines.Text +
      '|' + FormatFloat('0.0', TMemo(AControl).ViewportPosition.X) +
      ',' + FormatFloat('0.0', TMemo(AControl).ViewportPosition.Y) +
      // Text selection: SelStart / SelLength make EVERY selection
      // change (click into the text, drag a mark, Shift+Arrow, double click)
      // flip the hash at once, so the blue selection is re-captured
      // immediately instead of staying stale in the particle overlay.
      '|sel=' + IntToStr(TMemo(AControl).SelStart) + ',' + IntToStr(TMemo(AControl).SelLength)
  else if AControl is TCheckBox then
    S := S + '|chk=' + IntToStr(Ord(TCheckBox(AControl).IsChecked))
  else if AControl is TRadioButton then
    S := S + '|chk=' + IntToStr(Ord(TRadioButton(AControl).IsChecked))
  else if AControl is TStringGrid then
  begin
    // Grid FULL hash: selection + scroll position + the text of the cells
    // inside the visible row window. RowHeight gives uniform rows; the
    // window is bounded (32 rows / 16 columns) so huge grids stay cheap -
    // and scrolling flips the hash via ViewportPosition anyway.
    StrGrid := TStringGrid(AControl);
    S := S + '|grid=' + IntToStr(StrGrid.Row) + ',' + IntToStr(StrGrid.Col);
    VP := StrGrid.ViewportPosition;
    S := S + ';' + FormatFloat('0.0', VP.X) + ',' + FormatFloat('0.0', VP.Y);
    RowH := StrGrid.RowHeight;
    if RowH <= 0.001 then
      RowH := 20;
    R0 := Max(0, Trunc(VP.Y / RowH));
    R1 := Min(StrGrid.RowCount - 1, R0 + Trunc(StrGrid.Height / RowH) + 1);
    if R1 - R0 > 32 then
      R1 := R0 + 32;
    Cnt := Min(StrGrid.ColumnCount, 16);
    for R := R0 to R1 do
      for CIdx := 0 to Cnt - 1 do
        S := S + ';' + IntToStr(R) + ':' + IntToStr(CIdx) + '=' + StrGrid.Cells[CIdx, R];
  end
  else if AControl is TCustomGrid then
  begin
    // Grid LIGHT hash (e.g. TGrid): selection + scroll position only - no
    // Cells access here (the data lives in the model, not as plain text).
    Grid := TCustomGrid(AControl);
    S := S + '|grid=' + IntToStr(Grid.Row) + ',' + IntToStr(Grid.Col);
    VP := Grid.ViewportPosition;
    S := S + ';' + FormatFloat('0.0', VP.X) + ',' + FormatFloat('0.0', VP.Y);
  end
  else if AControl is TCustomScrollBox then
    S := S + '|vp=' + FormatFloat('0.0', TCustomScrollBox(AControl).ViewportPosition.X) +
      ',' + FormatFloat('0.0', TCustomScrollBox(AControl).ViewportPosition.Y)
  else if AControl is TTextControl then
    S := S + '|' + IntToStr(Length(TTextControl(AControl).Text)) + '|' + TTextControl(AControl).Text
  else if AControl is TCustomEdit then
    S := S + '|' + IntToStr(Length(TCustomEdit(AControl).Text)) + '|' + TCustomEdit(AControl).Text +
      // Text selection for edits: SelStart / SelLength flip the hash
      // on every mark change (TMemo is matched earlier above with the richer
      // branch; this branch covers TEdit / TCustomEdit descendants).
      '|sel=' + IntToStr(TCustomEdit(AControl).SelStart) + ',' + IntToStr(TCustomEdit(AControl).SelLength);
  Result := 2166136261;
  for I := 1 to Length(S) do
    Result := (Result xor Cardinal(Ord(S[I]))) * 16777619;
end;
{$Q+}{$R+}

function TFormParticleizer.OverlayHostLocalRect(AControl: TControl): TRect;
var
  AR, HR: TRectF;
begin
  // Bounds are stored in HOST-LOCAL pixels (the coordinate system the
  // layout mask paints in). AbsoluteRect is form-relative and already
  // includes every ancestor transform / scale, so subtract the host's own
  // absolute top-left to land the control at the same spot inside the
  // particle field.
  AR := AControl.AbsoluteRect;
  HR := Self.AbsoluteRect;
  Result := Rect(Round(AR.Left - HR.Left), Round(AR.Top - HR.Top),
    Round(AR.Right - HR.Left), Round(AR.Bottom - HR.Top));
end;

class function TFormParticleizer.CaptureTImageBGRA(
  AImage: TImage; out ABGRA: TBytes; out AW, AH: Integer): Boolean;
var
  Bmp: TBitmap;
  Data: TBitmapData;
  X, Y, DstIdx: Integer;
  C: TAlphaColorRec;
begin
  // Direct TImage capture: clear a control-sized bitmap to fully transparent,
  // draw the image bitmap stretched over the whole rect (matches how
  // RenderControlToCanvas maps a pctPNG / pctNative BGRA buffer onto the
  // control's Bounds) and read the real BGRA pixels - real alpha preserved,
  // no white/black two-pass reconstruction.
  Result := False;
  ABGRA := nil;
  AW := 0;
  AH := 0;
  if (AImage = nil) or (AImage.Bitmap = nil) or AImage.Bitmap.IsEmpty then
    Exit;
  AW := Max(1, Round(AImage.Width));
  AH := Max(1, Round(AImage.Height));
  Bmp := TBitmap.Create(AW, AH);
  try
    if Bmp.Canvas.BeginScene then
    try
      Bmp.Canvas.Clear(0);  // fully transparent
      Bmp.Canvas.DrawBitmap(AImage.Bitmap,
        RectF(0, 0, AImage.Bitmap.Width, AImage.Bitmap.Height),
        RectF(0, 0, AW, AH), 1.0, True);
    finally
      Bmp.Canvas.EndScene;
    end;
    SetLength(ABGRA, AW * AH * 4);
    if Bmp.Map(TMapAccess.Read, Data) then
    try
      for Y := 0 to AH - 1 do
      begin
        DstIdx := Y * AW * 4;
        for X := 0 to AW - 1 do
        begin
          C.Color := Data.GetPixel(X, Y);
          ABGRA[DstIdx]     := C.B;
          ABGRA[DstIdx + 1] := C.G;
          ABGRA[DstIdx + 2] := C.R;
          ABGRA[DstIdx + 3] := C.A;
          Inc(DstIdx, 4);
        end;
      end;
      Result := True;
    finally
      Bmp.Unmap(Data);
    end;
  finally
    Bmp.Free;
  end;
end;

class function TFormParticleizer.CaptureOverlayControlBGRA(
  AControl: TControl; out ABGRA: TBytes; out AW, AH: Integer): Boolean;
var
  BmpB, BmpW: TBitmap;
  DataB, DataW: TBitmapData;
  X, Y, DstIdx: Integer;
  CB, CW: TAlphaColorRec;
  AlphaR, AlphaG, AlphaB, A: Integer;
  R, G, B: Byte;
begin
  Result := False;
  ABGRA := nil;
  AW := 0;
  AH := 0;
  if (AControl = nil) or (AControl.Width <= 1) or (AControl.Height <= 1) then
    Exit;

  AW := Max(1, Round(AControl.Width));
  AH := Max(1, Round(AControl.Height));

  AControl.PrepareForPaint;

  // TImage fast-path: PaintTo on a TImage often renders nothing / alpha 0
  // (the image content lives in TImage.Bitmap and is painted by the style
  // machinery, not by PaintTo). If the bitmap is available, draw it DIRECTLY
  // onto a transparent TBitmap and read its real BGRA pixels - including the
  // true alpha channel - instead of reconstructing alpha from a two-pass
  // white/black difference. Falls back to the generic PaintTo path when the
  // bitmap is empty.
  if (AControl is TImage) and (TImage(AControl).Bitmap <> nil) and
     (not TImage(AControl).Bitmap.IsEmpty) then
  begin
    if CaptureTImageBGRA(TImage(AControl), ABGRA, AW, AH) then
      Exit(True);  // fast path succeeded - report success, do NOT fall through
  end;

  BmpB := TBitmap.Create(AW, AH);
  BmpW := TBitmap.Create(AW, AH);
  try
    // Pass 1: paint onto pure black
    if BmpB.Canvas.BeginScene then
    try
      BmpB.Canvas.Clear(TAlphaColors.Black);
      AControl.PaintTo(BmpB.Canvas, RectF(0, 0, AW, AH), AControl.Parent);
    finally
      BmpB.Canvas.EndScene;
    end;

    // Pass 2: paint onto pure white
    if BmpW.Canvas.BeginScene then
    try
      BmpW.Canvas.Clear(TAlphaColors.White);
      AControl.PaintTo(BmpW.Canvas, RectF(0, 0, AW, AH), AControl.Parent);
    finally
      BmpW.Canvas.EndScene;
    end;

    SetLength(ABGRA, AW * AH * 4);
    if BmpB.Map(TMapAccess.Read, DataB) then
    try
      if BmpW.Map(TMapAccess.Read, DataW) then
      try
        for Y := 0 to AH - 1 do
        begin
          DstIdx := Y * AW * 4;
          for X := 0 to AW - 1 do
          begin
            CB.Color := DataB.GetPixel(X, Y);
            CW.Color := DataW.GetPixel(X, Y);

            // Exact alpha reconstruction from the white-minus-black difference
            AlphaR := 255 - (Integer(CW.R) - Integer(CB.R));
            AlphaG := 255 - (Integer(CW.G) - Integer(CB.G));
            AlphaB := 255 - (Integer(CW.B) - Integer(CB.B));
            A := EnsureRange((AlphaR + AlphaG + AlphaB) div 3, 0, 255);

            if A > 12 then
            begin
              // Unpremultiply the color from the black pass
              R := EnsureRange((Integer(CB.R) * 255) div A, 0, 255);
              G := EnsureRange((Integer(CB.G) * 255) div A, 0, 255);
              B := EnsureRange((Integer(CB.B) * 255) div A, 0, 255);
            end
            else
            begin
              A := 0;
              R := 0;
              G := 0;
              B := 0;
            end;

            ABGRA[DstIdx]     := B;
            ABGRA[DstIdx + 1] := G;
            ABGRA[DstIdx + 2] := R;
            ABGRA[DstIdx + 3] := Byte(A);
            Inc(DstIdx, 4);
          end;
        end;
        Result := True;
      finally
        BmpW.Unmap(DataW);
      end;
    finally
      BmpB.Unmap(DataB);
    end;
  finally
    BmpW.Free;
    BmpB.Free;
  end;
end;

procedure TFormParticleizer.EnsureOverlayWindow;
var
  WC: TWndClassA;
begin
  // Hidden MESSAGE-ONLY window on the UI thread. WM_TIMER drives
  // ScanOverlayControls - a plain SetTimer keeps the whole scan strictly
  // on the UI thread (PaintTo must run there) while the render thread
  // stays completely untouched.
  if FOverlayWnd <> 0 then
    Exit;
  FOverlayWndProc := MakeObjectInstance(OverlayWndProc);
  // Per-instance class name: two hosts in one app must not share a window
  // class (each has its own WndProc trampoline).
  FOverlayClassName := AnsiString('FormParticleizerMsg' + IntToHex(NativeUInt(Self), 8));
  FillChar(WC, SizeOf(WC), 0);
  WC.lpfnWndProc := TFNWndProc(FOverlayWndProc);
  WC.hInstance := HInstance;
  WC.lpszClassName := PAnsiChar(FOverlayClassName);
  RegisterClassA(WC);
  FOverlayWnd := CreateWindowExA(0, PAnsiChar(FOverlayClassName), nil, 0,
    0, 0, 0, 0, OVERLAY_HWND_MESSAGE, 0, HInstance, nil);
  if FOverlayWnd <> 0 then
    SetTimer(FOverlayWnd, OVERLAY_TIMER_ID, Cardinal(FOverlayScanIntervalMS), nil)
  else
  begin
    // Window creation failed: drop the trampoline + class again so the
    // destructor does not clean up a half-initialized state.
    UnregisterClassA(PAnsiChar(FOverlayClassName), HInstance);
    FOverlayClassName := '';
    FreeObjectInstance(FOverlayWndProc);
    FOverlayWndProc := nil;
  end;
end;

procedure TFormParticleizer.ShutdownOverlayWindow;
begin
  // Full UI-thread teardown of the scan loop. Called from the destructor
  // BEFORE the render thread is joined, so no WM_TIMER can fire a scan
  // while teardown is in progress.
  if FOverlayWnd <> 0 then
  begin
    KillTimer(FOverlayWnd, OVERLAY_TIMER_ID);
    KillTimer(FOverlayWnd, OVERLAY_RECAPTURE_TIMER_ID);
    FRecaptureTimerArmed := False;
    DestroyWindow(FOverlayWnd);
    FOverlayWnd := 0;
  end;
  if FOverlayClassName <> '' then
  begin
    UnregisterClassA(PAnsiChar(FOverlayClassName), HInstance);
    FOverlayClassName := '';
  end;
  if FOverlayWndProc <> nil then
  begin
    FreeObjectInstance(FOverlayWndProc);
    FOverlayWndProc := nil;
  end;
end;

procedure TFormParticleizer.OverlayWndProc(var Msg: TMessage);
begin
  if (Msg.Msg = WM_TIMER) and (FOverlayWnd <> 0) then
  begin
    if Msg.WParam = OVERLAY_RECAPTURE_TIMER_ID then
    begin
      // One-shot post-dispatch re-capture (~25 ms after the last input-
      // driven force pass): FMX paints Memo text selections / grid cell
      // marks only after the first paint cycle, so the delayed second
      // capture makes the blue selection / selected cells visible in the
      // overlay guaranteed. One-shot: disarm first.
      KillTimer(FOverlayWnd, OVERLAY_RECAPTURE_TIMER_ID);
      FRecaptureTimerArmed := False;
      PerformImmediateTargetCaptures;
    end
    else
    begin
      // WM_TIMER from our SetTimer: run one overlay scan pass. Timer
      // messages are low priority and coalesced by the OS, so a slow
      // PaintTo burst can never flood the message queue.
      ScanOverlayControls;
    end;
    Msg.Result := 0;
  end
  else if (Msg.Msg = OVERLAY_FORCE_MSG) and (FOverlayWnd <> 0) then
  begin
    // OVERLAY_FORCE_MSG from the WH_GETMESSAGE input hook: an input event
    // (click / drag move / wheel / key) just finished dispatching. Mark
    // the control under the cursor + the focused control dirty NOW -
    // immediate PaintTo capture + NeedsRebuild, no hash-scan wait - so
    // the render thread rebuilds their blocks in the very next frame.
    ForceImmediateOverlayRefresh;
    Msg.Result := 0;
  end
  else
    Msg.Result := DefWindowProc(FOverlayWnd, Msg.Msg, Msg.WParam, Msg.LParam);
end;

{==============================================================================
  Immediate input refresh (UI thread)

  Clicks, text-selection drags, wheel and keyboard updates must appear in
  the particle overlay WITHOUT waiting for the throttled hash scan. The
  WH_GETMESSAGE hook (ParticleizerInputHookProc, unit level) flags the
  event by posting OVERLAY_FORCE_MSG; this section performs the dirty
  marking: immediate PaintTo capture of the control under the cursor and
  of Screen.ActiveControl, then NeedsRebuild (gentle) so the render
  thread's next RebuildLayoutMaskIfNeeded pass rebinds + uploads both
  blocks. Lock discipline is identical to ScanOverlayControls:
  classification / apply under FControlsLock, PaintTo with NO locks held.
==============================================================================}

procedure TFormParticleizer.EnsureInputHook;
var
  I: Integer;
  Found: Boolean;
begin
  // Register this host with the shared unit-level hook. UI thread only
  // (scan, hook proc, destructor all run there) - the observer array needs
  // no lock. The FIRST live host installs the hook, the LAST one unhooks
  // it, so two TFormParticleizer instances share exactly one filter.
  Found := False;
  for I := 0 to High(GInputObservers) do
    if GInputObservers[I] = Self then
    begin
      Found := True;
      Break;
    end;
  if Found then
    Exit;  // already registered (scan runs every 100 ms - stay idempotent)
  SetLength(GInputObservers, Length(GInputObservers) + 1);
  GInputObservers[High(GInputObservers)] := Self;
  Inc(GInputHookRefs);
  if (GInputHook = 0) and (GInputHookRefs = 1) then
    // Thread-scoped hook (hmod = 0 + current thread id): it fires when
    // THIS thread retrieves a message, i.e. exactly on the UI thread.
    // On failure GInputHook stays 0 - the regular throttled hash scan
    // remains the fallback and nothing else changes.
    GInputHook := SetWindowsHookEx(WH_GETMESSAGE, ParticleizerInputHookProc, 0, GetCurrentThreadId);
end;

procedure TFormParticleizer.ReleaseInputHook;
var
  I, J: Integer;
  Found: Boolean;
begin
  // Unregister this host; unhook when the last one leaves. No-op when
  // this instance never registered (e.g. the scan never ran before
  // destruction) - GInputHookRefs must never go negative.
  Found := False;
  for I := High(GInputObservers) downto 0 do
    if GInputObservers[I] = Self then
    begin
      for J := I to High(GInputObservers) - 1 do
        GInputObservers[J] := GInputObservers[J + 1];
      SetLength(GInputObservers, Length(GInputObservers) - 1);
      Found := True;
      Break;
    end;
  if not Found then
    Exit;
  Dec(GInputHookRefs);
  if GInputHookRefs <= 0 then
  begin
    if GInputHook <> 0 then
      UnhookWindowsHookEx(GInputHook);
    GInputHook := 0;
    GInputHookRefs := 0;
  end;
end;

procedure TFormParticleizer.QueueImmediateOverlayRefresh;
begin
  // Called from the hook proc at input-message rate (up to drag flood).
  // Coalesce: one pending OVERLAY_FORCE_MSG is enough - it is processed
  // after the input message was dispatched, so the capture always sees
  // the POST-event state, and further events while it is queued fold
  // into it.
  if csDestroying in ComponentState then
    Exit;
  if FForceScanQueued then
    Exit;
  // The message-only window receives the posted message; create it lazily
  // when no RegisterOverlayControl ever ran (idempotent, UI thread).
  EnsureOverlayWindow;
  if FOverlayWnd = 0 then
    Exit;
  FForceScanQueued := True;
  if not PostMessage(FOverlayWnd, OVERLAY_FORCE_MSG, 0, 0) then
    FForceScanQueued := False;  // rare queue failure - do not deadlock the flag
end;

procedure TFormParticleizer.ForceImmediateOverlayRefresh;
begin
  FForceScanQueued := False;
  if csDestroying in ComponentState then
    Exit;

  PerformImmediateTargetCaptures;

  TThread.ForceQueue(nil,
    procedure
    begin
      if not (csDestroying in ComponentState) then
        PerformImmediateTargetCaptures;
    end);
end;

procedure TFormParticleizer.PerformImmediateTargetCaptures;
var
  Pt: TPoint;
  LocalPt: TPointF;
  UnderCursor: TControl;
  Focused: TControl;
begin
  if csDestroying in ComponentState then
    Exit;

  // Dirty target 1: the mirrored control under the mouse cursor (innermost
  // visible overlay entry containing the point) - the Memo being selected
  // in, the TrackBar being dragged, the grid row being clicked.
  UnderCursor := nil;
  if GetCursorPos(Pt) then
  begin
    LocalPt := ScreenToLocal(PointF(Pt.X, Pt.Y));
    if (LocalPt.X >= 0) and (LocalPt.Y >= 0) and
       (LocalPt.X <= Width) and (LocalPt.Y <= Height) then
      UnderCursor := FindOverlayControlAt(Round(LocalPt.X), Round(LocalPt.Y));
  end;

  // Dirty target 2: the currently focused control - the edit being typed
  // into even when the cursor hovers somewhere else entirely.
  Focused := nil;
  if (Owner is TCommonCustomForm) and (TCommonCustomForm(Owner).Focused <> nil) and
     (TCommonCustomForm(Owner).Focused.GetObject is TControl) then
    Focused := TControl(TCommonCustomForm(Owner).Focused.GetObject);


  // Immediate re-capture (PaintTo) of both dirty targets.
  CaptureOverlayControlNow(UnderCursor);
  if (Focused <> nil) and (Focused <> UnderCursor) then
    CaptureOverlayControlNow(Focused);
end;

procedure TFormParticleizer.CaptureOverlayControlNow(AControl: TControl);
var
  Idx: Integer;
  Tick: Cardinal;
  BGRA: TBytes;
  W, H: Integer;
begin
  if (AControl = nil) or (csDestroying in AControl.ComponentState) then
    Exit;

  // ---------- classify (FControlsLock): mirrored + capturable? ----------
  FControlsLock.Enter;
  try
    Idx := FindOverlayIndex(AControl);   // reentrant critical section
    if Idx < 0 then
      Exit;                              // not mirrored -> hash scan owns it
    if (not FControls[Idx].Visible) or FControls[Idx].Despawning then
      Exit;                              // dormant / dissolving - leave it alone
    Tick := GetTickCount;
    // Immediate path floor: coalesces WM_MOUSEMOVE bursts during a drag
    // (~66 captures/s max) while clicks / keystrokes still capture
    // instantly. Deliberately 3x below OVERLAY_CAPTURE_THROTTLE_MS.
    if (Tick - FControls[Idx].LastCaptureTick) < OVERLAY_FORCE_THROTTLE_MS then
      Exit;
  finally
    FControlsLock.Leave;
  end;

  // ---------- capture (NO locks held! - scan phase 2 discipline) ----------
  if not CaptureOverlayControlBGRA(AControl, BGRA, W, H) then
    Exit;

  // ---------- apply (FControlsLock): mark dirty for the next frame ------
  FControlsLock.Enter;
  try
    // Re-find BY OBJECT: a despawn completion on the render thread may
    // have shifted FControls in between (same rule as scan phase 3).
    Idx := FindOverlayIndex(AControl);
    if Idx < 0 then
      Exit;
    if (not FControls[Idx].Visible) or FControls[Idx].Despawning then
      Exit;
    FControls[Idx].BGRA := BGRA;
    FControls[Idx].ImgW := W;
    FControls[Idx].ImgH := H;
    // Bounds recomputed NOW so the mask lands on the freshest position.
    FControls[Idx].Bounds := OverlayHostLocalRect(AControl);
    // Fresh state hash: the regular scan must not re-capture what we just
    // captured (the hash matches until the control changes again).
    FControls[Idx].LastStateHash := OverlayStateHash(AControl, True);
    FControls[Idx].LastCaptureTick := GetTickCount;
    // THE DIRTY FLAG: in-place 1:1 update of this control's own SSBO
    // block - home / color / flags refreshed per pixel, pos / vel of the
    // running particles preserved (gentle, no explode, no scatter).
    FControls[Idx].NeedsRebuild := True;
    FControls[Idx].ExplodeOnRebuild := False;
  finally
    FControlsLock.Leave;
  end;
end;

function TFormParticleizer.FindOverlayControlAt(AX, AY: Integer): TControl;
var
  I, Best, BestArea, Area: Integer;
begin
  // Innermost visible overlay entry containing the point (smallest rect
  // wins - a TEdit inside a TPanel subtree beats its container siblings).
  // Only REAL mirrored controls qualify (Control <> nil = pctNative
  // overlay entry); virtual pipeline entries have no live control.
  Result := nil;
  Best := -1;
  BestArea := MaxInt;
  FControlsLock.Enter;
  try
    for I := 0 to High(FControls) do
      if (FControls[I].Control <> nil) and FControls[I].Visible and
         (not FControls[I].Despawning) and
         FControls[I].Bounds.Contains(Point(AX, AY)) then
      begin
        Area := FControls[I].Bounds.Width * FControls[I].Bounds.Height;
        if Area < BestArea then
        begin
          BestArea := Area;
          Best := I;
        end;
      end;
    if Best >= 0 then
      Result := FControls[Best].Control;
  finally
    FControlsLock.Leave;
  end;
end;

{==============================================================================
  Mouse handling (UI thread)

  The base control already routes FMX MouseMove/MouseDown/MouseUp into
  these overrides, so no child HWND subclassing is needed. All state is
  written under FMouseLock; the render thread reads it via
  ApplyMouseStateUniforms.
==============================================================================}
procedure TFormParticleizer.MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Single);
var
  BtnIdx: Integer;
  EditIdx: Integer;
  OldFocus: Integer;
  Ctl: TParticleControl;
  Handler: TParticleClickEvent;
  Xi, Yi: Integer;
begin
  inherited;
  if Button <> TMouseButton.mbLeft then
    Exit;
  Xi := Round(X);
  Yi := Round(Y);

  // Snapshot the current edit focus so we can retire the old caret when it
  // changes. Read lock-free (aligned int; a one-frame-stale value is harmless).
  OldFocus := FFocusedIndex;

  // Edit hit-test FIRST: clicking a pctEdit focuses it and shows the caret.
  // This takes priority over the button hit-test so an edit sitting over a
  // button region still focuses instead of clicking through to the button.
  EditIdx := HitTestEditable(Xi, Yi);
  if EditIdx >= 0 then
  begin
    FMouseLock.Enter;
    try
      FFocusedIndex := EditIdx;
      // Show the caret immediately: jump the blink accumulator to 0.25 s, the
      // peak of the sine envelope (uCursorBlink = sin(0.25*2*pi) = 1.0), so a
      // freshly focused edit shows a full-bright caret right away instead of
      // fading in from 0. The on-phase then continues its natural 0.5 s cycle.
      FCursorOnPhase := True;
      FCursorBlinkAccum := 0.25;
    finally
      FMouseLock.Leave;
    end;
    // Flag the focused edit for a same-frame gentle rebuild so its caret
    // appears. If focus MOVED from another edit, flag the old one too so its
    // caret disappears in the same frame - no orphaned caret left behind.
    // (The old FMorphControlIdx + FMorphControlIdx2 two-slot scheme is
    // subsumed: both edits are simply flagged and both rebuild together.)
    FControlsLock.Enter;
    try
      if (OldFocus >= 0) and (OldFocus < Length(FControls)) and (OldFocus <> EditIdx) then
      begin
        FControls[OldFocus].NeedsRebuild := True;
        FControls[OldFocus].ExplodeOnRebuild := False;
      end;
      if (EditIdx >= 0) and (EditIdx < Length(FControls)) then
      begin
        FControls[EditIdx].NeedsRebuild := True;
        FControls[EditIdx].ExplodeOnRebuild := False;
      end;
    finally
      FControlsLock.Leave;
    end;
    Exit;
  end;

  // Not an edit click: clear the focus. If an edit WAS focused, gently morph
  // it so its '|' caret disappears (otherwise it would linger as orphaned
  // particles until the next resize / morph of that edit).
  if OldFocus >= 0 then
  begin
    FMouseLock.Enter;
    try
      FFocusedIndex := -1;
    finally
      FMouseLock.Leave;
    end;
    // Flag the previously focused edit for a same-frame gentle rebuild so its
    // caret disappears (otherwise it would linger as orphaned particles until
    // the next resize / morph of that edit).
    FControlsLock.Enter;
    try
      if (OldFocus >= 0) and (OldFocus < Length(FControls)) then
      begin
        FControls[OldFocus].NeedsRebuild := True;
        FControls[OldFocus].ExplodeOnRebuild := False;
      end;
    finally
      FControlsLock.Leave;
    end;
  end;

  // Button hit-test. Only a click on the empty background triggers the
  // global shockwave (FClickPulse). A click on a button must NOT shake
  // the rest of the UI - it just fires the button's OnClick handler so
  // the surrounding particle field stays calm. This removes the "screen
  // quake" that used to fire on every Morph / Toggle Dust press and
  // made the whole UI feel jittery.
  BtnIdx := HitTestButton(Xi, Yi);
  if BtnIdx < 0 then
  begin
    FMouseLock.Enter;
    try
      FClickPulse := 1.0;
      FClickX := X;
      FClickY := Y;
    finally
      FMouseLock.Leave;
    end;
    Exit;
  end;

  // Button hit: no global FClickPulse, just a localized edge flash on the
  // clicked button (uBtnClickFlash) plus the click handler. Pin
  // FHoveredIndex to the clicked button so ApplyMouseStateUniforms sends
  // its rect as uHoverRect during the flash - the edge glow + flash then
  // land on exactly the button that was pressed. The rest of the particle
  // field keeps breathing undisturbed (no screen shake).
  FMouseLock.Enter;
  try
    FBtnClickFlash := 1.0;
    FHoveredIndex := BtnIdx;
  finally
    FMouseLock.Leave;
  end;
  FControlsLock.Enter;
  try
    Ctl := FControls[BtnIdx];
  finally
    FControlsLock.Leave;
  end;
  Handler := Ctl.OnClick;
  if Assigned(Handler) then
    Handler(Self);
end;

procedure TFormParticleizer.MouseMove(Shift: TShiftState; X, Y: Single);
var
  OldX, OldY: Single;
  Xi, Yi: Integer;
  NewHover: Integer;
begin
  inherited;
  FMouseLock.Enter;
  try
    OldX := FMouseX;
    OldY := FMouseY;
    if OldX < 0 then
      OldX := X;
    if OldY < 0 then
      OldY := Y;
    FMouseDX := FMouseDX + (X - OldX);
    FMouseDY := FMouseDY + (Y - OldY);
    FMouseX := X;
    FMouseY := Y;
  finally
    FMouseLock.Leave;
  end;
  Xi := Round(X);
  Yi := Round(Y);
  NewHover := HitTestButton(Xi, Yi);
  FMouseLock.Enter;
  try
    if NewHover <> FHoveredIndex then
      FHoveredIndex := NewHover;
  finally
    FMouseLock.Leave;
  end;
end;

procedure TFormParticleizer.MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Single);
begin
  inherited;
end;

procedure TFormParticleizer.DoMouseLeave;
begin
  inherited;
  FMouseLock.Enter;
  try
    FHoveredIndex := -1;
    FMouseX := -1;
    FMouseY := -1;
    FMouseDX := 0;
    FMouseDY := 0;
  finally
    FMouseLock.Leave;
  end;
end;

{==============================================================================
  GL initialization (runs on the render thread, inside RenderEffect)

  Creates the invisible dummy window, the GL 4.3 Core context, loads the
  entry points, compiles the shaders, allocates the SSBO and textures.

  IMPORTANT: this function leaves the GL context CURRENT. It must NOT
  call wglMakeCurrent(0,0) at the end, because RenderEffect continues to
  use the context right after this function returns.
==============================================================================}
function TFormParticleizer.InitOffscreenGL: Boolean;
var
  PFD: TPixelFormatDescriptor;
  PF: Integer;
  TempCtx: HGLRC;
  Attribs: array[0..6] of Integer;
begin
  if FGLReady then
    Exit(True);
  if FGLFailed then
    Exit(False);
  try
    FDummyWnd := CreateWindowEx(0, 'STATIC', 'FormParticleizerDummy', WS_POPUP, 0, 0, 16, 16, 0, 0, HInstance, nil);
    if FDummyWnd = 0 then
      raise Exception.Create('CreateWindowEx failed');
    FDummyDC := GetDC(FDummyWnd);
    FillChar(PFD, SizeOf(PFD), 0);
    PFD.nSize := SizeOf(PFD);
    PFD.nVersion := 1;
    PFD.dwFlags := PFD_DRAW_TO_WINDOW or PFD_SUPPORT_OPENGL or PFD_DOUBLEBUFFER;
    PFD.iPixelType := PFD_TYPE_RGBA;
    PFD.cColorBits := 32;
    PF := ChoosePixelFormat(FDummyDC, @PFD);
    if PF = 0 then
      raise Exception.Create('ChoosePixelFormat failed');
    if not SetPixelFormat(FDummyDC, PF, @PFD) then
      raise Exception.Create('SetPixelFormat failed');
    TempCtx := wglCreateContext(FDummyDC);
    if TempCtx = 0 then
      raise Exception.Create('wglCreateContext (temp) failed');
    if not wglMakeCurrent(FDummyDC, TempCtx) then
      raise Exception.Create('wglMakeCurrent (temp) failed');
    wglCreateContextAttribsARB := wglGetProcAddress('wglCreateContextAttribsARB');
    if Assigned(wglCreateContextAttribsARB) then
    begin
      Attribs[0] := WGL_CONTEXT_MAJOR_VERSION_ARB;
      Attribs[1] := 4;
      Attribs[2] := WGL_CONTEXT_MINOR_VERSION_ARB;
      Attribs[3] := 3;
      Attribs[4] := WGL_CONTEXT_PROFILE_MASK_ARB;
      Attribs[5] := WGL_CONTEXT_CORE_PROFILE_BIT;
      Attribs[6] := 0;
      FGLContext := wglCreateContextAttribsARB(FDummyDC, 0, @Attribs[0]);
      wglMakeCurrent(0, 0);
      wglDeleteContext(TempCtx);
      if FGLContext = 0 then
        raise Exception.Create('wglCreateContextAttribsARB (4.3 core) failed');
      if not wglMakeCurrent(FDummyDC, FGLContext) then
        raise Exception.Create('wglMakeCurrent (4.3 core) failed');
    end
    else
      FGLContext := TempCtx;

    LoadGLFunctions;
    InitShaders;
    if (FParticleProgram = 0) or (FDecayProgram = 0) then
      raise Exception.Create('Shader compilation failed (particle=' + IntToStr(FParticleProgram) + ', decay=' + IntToStr(FDecayProgram) + ')');
    // Compute the simulation resolution from the live control size BEFORE
    // allocating any GL resources. Above the fullscreen threshold this
    // scales the texture, PBO, layout mask and particle budget by
    // SimResolutionScale immediately (oriented on uSkiaGPULiquid).
    // InitGLResources sizes the SSBO from FSimWidth/FSimHeight so the
    // active particle count is correct from the very first frame.
    UpdateSimResolution(Max(1, Round(Width)), Max(1, Round(Height)));
    FTexWidth := FSimWidth;
    FTexHeight := FSimHeight;
    InitGLResources;
    ResizeTextures(FTexWidth, FTexHeight);
    FGLReady := True;
    // Deliberately NO wglMakeCurrent(0,0) here. RenderEffect continues
    // to use the context right after this function returns.
    Result := True;
  except
    on E: Exception do
    begin
      FErrorMsg := E.Message;
      FGLFailed := True;
      OutputDebugStringA(PAnsiChar('FormParticleizer InitOffscreenGL: ' + E.Message));
      Result := False;
    end;
  end;
end;

procedure TFormParticleizer.CleanupOffscreenGL;
begin
  if FGLContext <> 0 then
  begin
    if (FDummyDC <> 0) and wglMakeCurrent(FDummyDC, FGLContext) then
    begin
      if FParticleProgram <> 0 then
      begin
        glDeleteProgram(FParticleProgram);
        FParticleProgram := 0;
      end;
      if FDecayProgram <> 0 then
      begin
        glDeleteProgram(FDecayProgram);
        FDecayProgram := 0;
      end;
      if FBlitProgram <> 0 then
      begin
        glDeleteProgram(FBlitProgram);
        FBlitProgram := 0;
      end;
      if FOutputTex <> 0 then
      begin
        glDeleteTextures(1, @FOutputTex);
        FOutputTex := 0;
      end;
      // Liquid-glass post resources (target texture, FBO, VAO).
      if FPostTex <> 0 then
      begin
        glDeleteTextures(1, @FPostTex);
        FPostTex := 0;
      end;
      if FBlitFBO <> 0 then
      begin
        glDeleteFramebuffers(1, @FBlitFBO);
        FBlitFBO := 0;
      end;
      FPostFBOOk := False;
      FPostReady := False;
      if FVAO <> 0 then
      begin
        glDeleteVertexArrays(1, @FVAO);
        FVAO := 0;
      end;
      if FParticleSSBO <> 0 then
      begin
        glDeleteBuffers(1, @FParticleSSBO);
        FParticleSSBO := 0;
      end;
      if (FPBOs[0] <> 0) or (FPBOs[1] <> 0) then
      begin
        glDeleteBuffers(2, @FPBOs[0]);
        FPBOs[0] := 0;
        FPBOs[1] := 0;
      end;
      wglMakeCurrent(0, 0);
    end;
    wglDeleteContext(FGLContext);
    FGLContext := 0;
  end;
  if (FDummyWnd <> 0) and (FDummyDC <> 0) then
    ReleaseDC(FDummyWnd, FDummyDC);
  if FDummyWnd <> 0 then
    DestroyWindow(FDummyWnd);
  FDummyWnd := 0;
  FDummyDC := 0;
  FGLReady := False;
end;



procedure TFormParticleizer.ResizeTextures(NewW, NewH: Integer);
var
  BI: TBitmapInfo;
  I: Integer;
  NewSize: NativeInt;
begin
  if (NewW <= 0) or (NewH <= 0) then
    Exit;
  if (FOutputTex <> 0) and (FTexWidth = NewW) and (FTexHeight = NewH) then
    Exit;

  if FOutputTex <> 0 then
    glDeleteTextures(1, @FOutputTex);

  FTexWidth := NewW;
  FTexHeight := NewH;

  glGenTextures(1, @FOutputTex);
  glBindTexture(GL_TEXTURE_2D, FOutputTex);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
  glTexStorage2D(GL_TEXTURE_2D, 1, GL_RGBA8, NewW, NewH);
  glBindTexture(GL_TEXTURE_2D, 0);

  // Liquid-glass post target: same size / format as FOutputTex. The screen
  // shader renders FOutputTex into FPostTex (FBlitFBO), and the PBO
  // readback then reads FPostTex. Recreated together with FOutputTex so
  // both textures always track FTexWidth / FTexHeight.
  if FPostTex <> 0 then
    glDeleteTextures(1, @FPostTex);
  FPostTex := 0;
  if (FBlitFBO <> 0) and Assigned(glDeleteFramebuffers) then
  begin
    glDeleteFramebuffers(1, @FBlitFBO);
    FBlitFBO := 0;
  end;
  FPostFBOOk := False;
  if Assigned(glGenTextures) then
  begin
    glGenTextures(1, @FPostTex);
    glBindTexture(GL_TEXTURE_2D, FPostTex);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    glTexStorage2D(GL_TEXTURE_2D, 1, GL_RGBA8, NewW, NewH);
    glBindTexture(GL_TEXTURE_2D, 0);
    if Assigned(glGenFramebuffers) then
    begin
      glGenFramebuffers(1, @FBlitFBO);
      glBindFramebuffer(GL_FRAMEBUFFER, FBlitFBO);
      glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, FPostTex, 0);
      FPostFBOOk := glCheckFramebufferStatus(GL_FRAMEBUFFER) = GL_FRAMEBUFFER_COMPLETE;
      glBindFramebuffer(GL_FRAMEBUFFER, 0);
    end;
  end;

  SetLength(FPixelBuffer, NewW * NewH * 4);
  FillChar(Pointer(FPixelBuffer)^, Length(FPixelBuffer), 0);

  for I := 0 to 1 do
    if FPBOs[I] <> 0 then
      glDeleteBuffers(1, @FPBOs[I]);
  FPBOs[0] := 0;
  FPBOs[1] := 0;
  glGenBuffers(2, @FPBOs[0]);
  NewSize := NativeInt(NewW) * NativeInt(NewH) * 4;
  FPBOSize := NewSize;
  for I := 0 to 1 do
  begin
    glBindBuffer(GL_PIXEL_PACK_BUFFER, FPBOs[I]);
    glBufferData(GL_PIXEL_PACK_BUFFER, NewSize, nil, GL_STREAM_READ);
  end;
  glBindBuffer(GL_PIXEL_PACK_BUFFER, 0);
  FPBOIndex := 0;
  FPBOHasData := False;

  FLayoutMaskLock.Enter;
  try
    SetLength(FLayoutMask, NativeInt(NewW) * NativeInt(NewH) * 4);
    FillChar(Pointer(FLayoutMask)^, Length(FLayoutMask), 0);
    FLayoutDirty := True;
  finally
    FLayoutMaskLock.Leave;
  end;

  if FDIB <> 0 then
  begin
    DeleteObject(FDIB);
    FDIB := 0;
  end;
  if FDIBDC <> 0 then
  begin
    DeleteDC(FDIBDC);
    FDIBDC := 0;
  end;

  FillChar(BI, SizeOf(BI), 0);
  BI.bmiHeader.biSize := SizeOf(BI.bmiHeader);
  BI.bmiHeader.biWidth := NewW;
  BI.bmiHeader.biHeight := -NewH;   // negative height = top-down DIB
  BI.bmiHeader.biPlanes := 1;
  BI.bmiHeader.biBitCount := 32;
  BI.bmiHeader.biCompression := BI_RGB;
  FDIBInfo := BI;

  FDIBDC := CreateCompatibleDC(0);
  FDIB := CreateDIBSection(FDIBDC, FDIBInfo, DIB_RGB_COLORS, FDIBBits, 0, 0);
  if FDIB <> 0 then
    SelectObject(FDIBDC, FDIB);
end;

{==============================================================================
  Public entry point
==============================================================================}
procedure TFormParticleizer.InitGL;
begin
  // Just start the base render thread. The GL context is created lazily
  // in RenderEffect on the render thread. Active is idempotent.
  if not Active then
    Active := True;
end;

{==============================================================================
  Base hooks
==============================================================================}
procedure TFormParticleizer.UpdateLogic(const DeltaTime: Double);
begin
  inherited;
  // The overlay scan runs unconditionally: it auto-registers every visual
  // control of the parent form recursively, so a host that was just
  // parented discovers its whole form even before anything was registered
  // explicitly.
  FOverlayScanAccum := FOverlayScanAccum + DeltaTime;
  if FOverlayScanAccum * 1000.0 >= FOverlayScanIntervalMS then
  begin
    FOverlayScanAccum := 0;
    TThread.Queue(nil, ScanOverlayControls);
  end;
end;


procedure TFormParticleizer.RenderEffect(const ACanvas: ISkCanvas; const ADest: TRectF; const ATime: Double);
var
  ViewW, ViewH: Integer;
  NeedResize: Boolean;
  ImgInfo: TSkImageInfo;
  GPUImg: ISkImage;
  ReadPBO, WritePBO: Cardinal;
  Mapped: Pointer;
begin
  ViewW := Round(ADest.Width);
  ViewH := Round(ADest.Height);
  if (ViewW <= 0) or (ViewH <= 0) then
    Exit;

  if not Active then
  begin
    inherited RenderEffect(ACanvas, ADest, ATime);
    Exit;
  end;

  // Lazy GL init on the render thread. This is the same pattern as
  // uSkiaGPULiquid and uGPUParticlePageControl.
  if not InitOffscreenGL then
  begin
    ACanvas.Clear($FF1A0000);
    Exit;
  end;

  wglMakeCurrent(FDummyDC, FGLContext);

  // Refresh the simulation resolution every frame: above the fullscreen
  // threshold it tracks SimResolutionScale, below it stays 1:1. Texture,
  // PBO, layout mask and the ambient dust pool all track FSim* so the
  // whole pipeline scales together when crossing the fullscreen threshold.
  // The particle count is NOT derived here: FActiveParticleCount is owned
  // by the dynamic slot layout (RecomputeSlotLayout) and grows with the
  // sum of the control areas plus the ambient pool.
  UpdateSimResolution(ViewW, ViewH);

  // Resize GL resources if either the UI thread flagged a resize OR the
  // sim resolution drifted (crossing the fullscreen threshold). The
  // early-out inside ResizeTextures keeps this a no-op when nothing
  // changed.
  FGLLock.Enter;
  try
    NeedResize := FResizePending;
    FResizePending := False;
  finally
    FGLLock.Leave;
  end;
  if (FSimWidth <> FTexWidth) or (FSimHeight <> FTexHeight) then
    NeedResize := True;
  if NeedResize and (FSimWidth > 1) and (FSimHeight > 1) then
    ResizeTextures(FSimWidth, FSimHeight);

  // Tick the active despawn timers (render thread). Overlay entries are
  // only retired here (dormant + own particle block zeroed + uploaded -
  // no MarkLayoutDirty, the screen and background stay untouched); virtual
  // controls are removed for real, and TickDespawn then flags
  // MarkLayoutDirty so the RebuildLayoutMaskIfNeeded right after reclaims
  // their particles in the same frame - no one-frame ghost.
  TickDespawn(1.0 / Max(1, TargetFPS));

  RebuildLayoutMaskIfNeeded;

  // ---- Zero-copy async readback (oriented on uSkiaGPULiquid) ----
  // Map the PREVIOUS frame's PBO and KEEP it mapped through the compute
  // dispatch and the next glGetTexImage. The compute writes to FOutputTex,
  // glGetTexImage writes to the OTHER PBO (WritePBO) - neither touches
  // ReadPBO, so the mapping stays valid. The PBO is only unmapped AFTER
  // the DrawImageRect below, because TSkImage.MakeFromRaster is lazy and
  // only reads the pointer during the draw - the frame never copies the
  // full sim framebuffer through the CPU.
  Mapped := nil;
  ReadPBO := 0;
  if FPBOHasData then
  begin
    ReadPBO := FPBOs[FPBOIndex xor 1];
    glBindBuffer(GL_PIXEL_PACK_BUFFER, ReadPBO);
    Mapped := glMapBufferRange(GL_PIXEL_PACK_BUFFER, 0, FPBOSize, GL_MAP_READ_BIT);
    // Intentionally do NOT unbind / unmap yet - see the draw section below.
  end;

  DispatchDecayPass;
  DispatchComputeFrame(1.0 / Max(1, TargetFPS), ATime);

  // Liquid-glass post pass (final screen shader): refracts the finished
  // uOutput image around the cursor into FPostTex. On any failure it sets
  // FPostReady = False and the readback below falls back to FOutputTex -
  // the pipeline then behaves exactly like the pre-glass version.
  DispatchBlitPass(ATime);

  // Issue async glGetTexImage into the write PBO. Returns immediately;
  // the DMA is consumed one frame later at the top of this procedure.
  // Source is FPostTex (the liquid-glass result) when the post pass ran,
  // otherwise FOutputTex directly.
  WritePBO := FPBOs[FPBOIndex];
  glBindBuffer(GL_PIXEL_PACK_BUFFER, WritePBO);
  if FPostReady then
    glBindTexture(GL_TEXTURE_2D, FPostTex)
  else
    glBindTexture(GL_TEXTURE_2D, FOutputTex);
  glGetTexImage(GL_TEXTURE_2D, 0, GL_BGRA, GL_UNSIGNED_BYTE, nil);
  glBindTexture(GL_TEXTURE_2D, 0);
  glBindBuffer(GL_PIXEL_PACK_BUFFER, 0);

  FPBOIndex := FPBOIndex xor 1;
  FPBOHasData := True;

  ACanvas.Clear(TAlphaColors.Black);
  if Mapped <> nil then
  begin
    // Zero-copy path: draw directly from the still-mapped PBO pointer.
    // MakeFromRaster is lazy - it only dereferences Mapped during the
    // DrawImageRect call, so we MUST keep the PBO mapped until the draw
    // finishes. Upscale from sim resolution to the full view rect via
    // TSkSamplingOptions.Low (fast bilinear, no expensive mipmap / bicubic
    // filter on the iGPU so the fullscreen blit stays cheap).
    ImgInfo := TSkImageInfo.Create(FTexWidth, FTexHeight, TSkColorType.BGRA8888, TSkAlphaType.Premul);
    GPUImg := TSkImage.MakeFromRaster(ImgInfo, Mapped, FTexWidth * 4);
    if Assigned(GPUImg) then
      ACanvas.DrawImageRect(GPUImg, RectF(0, 0, FTexWidth, FTexHeight), RectF(0, 0, ViewW, ViewH), TSkSamplingOptions.Low);
    // Unmap AFTER the draw. glGetTexImage above re-bound the pack buffer to
    // WritePBO then 0, so re-bind ReadPBO here to unmap the right buffer.
    glBindBuffer(GL_PIXEL_PACK_BUFFER, ReadPBO);
    glUnmapBuffer(GL_PIXEL_PACK_BUFFER);
    glBindBuffer(GL_PIXEL_PACK_BUFFER, 0);
  end
  else if (FPixelBuffer <> nil) and (Length(FPixelBuffer) >= FTexWidth * FTexHeight * 4) then
  begin
    // Fallback: if the PBO mapping failed (rare driver hiccup / first
    // frame), fall back to the pre-allocated CPU buffer so the surface
    // never goes black on a transient mapping failure.
    ImgInfo := TSkImageInfo.Create(FTexWidth, FTexHeight, TSkColorType.BGRA8888, TSkAlphaType.Premul);
    GPUImg := TSkImage.MakeFromRaster(ImgInfo, Pointer(FPixelBuffer), FTexWidth * 4);
    if Assigned(GPUImg) then
      ACanvas.DrawImageRect(GPUImg, RectF(0, 0, FTexWidth, FTexHeight), RectF(0, 0, ViewW, ViewH), TSkSamplingOptions.Low);
  end;
end;

procedure TFormParticleizer.Resize;
begin
  inherited;
  if FGLReady and (Round(Width) > 1) and (Round(Height) > 1) then
  begin
    FGLLock.Enter;
    try
      FResizePending := True;
    finally
      FGLLock.Leave;
    end;
  end;
end;

{==============================================================================
  Constructor / destructor / properties
==============================================================================}
constructor TFormParticleizer.Create(AOwner: TComponent);
var
  I: Integer;
begin
  inherited;
  Width := 800;
  Height := 600;
  FGLReady := False;
  FGLFailed := False;
  FOutputTex := 0;
  FParticleSSBO := 0;
  FActiveParticleCount := 0;
  FAllocatedParticles := 0;
  FBoundStart := 0;
  FBoundCount := 0;
  FAmbientCount := 0;
  FTexWidth := 0;
  FTexHeight := 0;
  FViewWidth := 0;
  FViewHeight := 0;
  FSimWidth := 0;
  FSimHeight := 0;
  FLocP_AmbientCount := -1;
  FLocP_BtnClickFlash := -1;
  FLocP_DespawnRects := -1;
  FLocP_DespawnFades := -1;
  FLocP_DespawnCount := -1;
  FLocP_FocusRect := -1;
  FLocP_FocusGlow := -1;
  FLocP_CursorRect := -1;
  FLocP_CursorBlink := -1;
  FLocP_UIStyle := -1;
  FLocP_HoverMode := -1;
  FLocP_HoverRunnerGlow := -1;
  FLocD_ParticleCount := -1;
  FAmbientDensity := 0.35;
  FTrailPersistence := 0.84;
  // Live-tunable effect parameter defaults.
  FSpringStiffness := 220.0;     // bound spring force (k)
  FHoverGlowStrength := 1.0;     // hover / LED-strip brightness
  FMouseRepelForce := 0.02;      // gentle rubber-like mouse nudge (no galaxy swirl)
  FSimResolutionScale := 1.0;    // full 1:1 sharpness everywhere (lower via slider if needed)
  FBackgroundEffect := pbeSnowMelt;
  FHoverEffect := pheMagnetPull;
  FSpawnEffect := pseSwarmIn;
  FDespawnEffect := pdeExplodeOut;
  FMorphEffect := pmeCloudReform;
  FUIStyle := pusSolidFluid;
  FHoveredIndex := -1;
  FClickPulse := 0;
  FBtnClickFlash := 0;
  // pctEdit focus + caret blink defaults: no focus, caret starts in the
  // on-phase (so a freshly focused edit shows '|' immediately before the
  // first toggle), blink accumulator at 0.
  FFocusedIndex := -1;
  FCursorBlinkAccum := 0;
  FCursorOnPhase := True;
  // Multi-despawn slots: none active at construction.
  for I := 0 to MAX_DESPAWN_SLOTS - 1 do
  begin
    FDespawnSlots[I].Active := False;
    FDespawnSlots[I].ControlIdx := -1;
    FDespawnSlots[I].Timer := 0;
  end;
  // Spawn request queue: empty.
  SetLength(FSpawnQueue, 0);
  // Overlay defaults: no scan window yet (created on first
  // RegisterOverlayControl), scan every 100 ms, underlying real controls
  // stay visible unless the app opts in to hiding them at Opacity 0.001.
  FOverlayWnd := 0;
  FOverlayWndProc := nil;
  FOverlayClassName := '';
  FOverlayScanIntervalMS := OVERLAY_SCAN_INTERVAL_DEFAULT;
  FHideUnderlyingControls := False;
  // Immediate input refresh: nothing queued yet (the WH_GETMESSAGE
  // observer installs itself on the first overlay scan).
  FForceScanQueued := False;
  FRecaptureTimerArmed := False;
  // Soft temporal hover fading: both envelopes start fully faded out (no
  // snap-in on the first frame with the cursor inside the form).
  FCurrentHoverGlow := 0;
  FHoverRunnerGlow := 0;
  FMouseX := -1;
  FMouseY := -1;
  FMouseDX := 0;
  FMouseDY := 0;
  FResizePending := False;
  FPBOHasData := False;
  FPBOIndex := 0;
  FPBOSize := 0;
  FPBOs[0] := 0;
  FPBOs[1] := 0;
  FGLLock := TCriticalSection.Create;
  FMouseLock := TCriticalSection.Create;
  FControlsLock := TCriticalSection.Create;
  FLayoutMaskLock := TCriticalSection.Create;
  HitTest := False;
  // 50 FPS target (not 60): 20 ms/frame instead of 16.6 ms gives the iGPU
  // ~3.4 ms of headroom per frame for compute + decay + PBO DMA + Skia blit,
  // which is often the difference between an occasional micro-stutter and a
  // perfectly even cadence in fullscreen. Exposed via TargetFPS so the user
  // can raise it to 60 on a discrete GPU.
  TargetFPS := 50;
end;

destructor TFormParticleizer.Destroy;
begin
  // ---- Stop the overlay scan FIRST ----
  // The WM_TIMER callback runs on the UI thread (this thread) and must
  // never fire again once the render thread / GL teardown below starts.
  ShutdownOverlayWindow;
  // ---- Stop the immediate input observer too ----
  // The WH_GETMESSAGE hook only ever fires on this thread (UI thread), so
  // releasing it here is race-free; when this is the last live host the
  // shared hook is unhooked and plain FMX message handling is restored.
  // Unregistration happens BEFORE any further teardown step - after this
  // point the hook can no longer reach this (destroying) instance.
  ReleaseInputHook;
  // ---- Clean OpenGL shutdown ----
  // The render thread owns the offscreen GL context and issues GL calls every
  // frame. On Intel drivers, destroying the context / GL resources while the
  // render thread is still mid-frame corrupts the driver state and crashes the
  // process on close. So the order here is MANDATORY:
  //   1. Active := False  -> signals the render thread to stop its loop.
  //   2. inherited       -> the base class joins (waits for) the render thread
  //                         so it is guaranteed dead before we touch GL state.
  //   3. CleanupOffscreenGL -> now runs with no other thread touching GL; safe
  //                            to delete textures / PBOs / SSBOs / programs.
  // Steps 1 + 2 MUST run before step 3 - never reorder.
  Active := False;
  inherited;
  CleanupOffscreenGL;
  FreeAndNil(FGLLock);
  FreeAndNil(FMouseLock);
  FreeAndNil(FControlsLock);
  FreeAndNil(FLayoutMaskLock);
end;

procedure TFormParticleizer.SetAmbientDensity(const Value: Single);
var
  V: Single;
begin
  V := EnsureRange(Value, 0.0, 0.5);
  if Abs(V - FAmbientDensity) < 1e-4 then
    Exit;
  FAmbientDensity := V;
  // NO MarkLayoutDirty: the uAmbientCount uniform drives the per-particle
  // ambient budget gate directly on the GPU, so toggling dust changes a
  // single uint read by the render thread in DispatchComputeFrame and
  // never rebuilds the layout mask or re-uploads the SSBO. Toggling dust
  // therefore reacts in real time without any frame drop.
end;

procedure TFormParticleizer.SetTrailPersistence(const Value: Single);
begin
  FTrailPersistence := EnsureRange(Value, 0.70, 0.98);
end;

procedure TFormParticleizer.SetOverlayScanIntervalMS(const Value: Integer);
begin
  FOverlayScanIntervalMS := Max(10, Value);
  // Live restart: an already-queued WM_TIMER keeps its old period, all
  // following ones use the new interval. No-op while the overlay window
  // does not exist yet (it picks the value up when created).
  if FOverlayWnd <> 0 then
    SetTimer(FOverlayWnd, OVERLAY_TIMER_ID, Cardinal(FOverlayScanIntervalMS), nil);
end;

{ Design-time registration: drop TFormParticleizer onto a form (tool
  palette, "GPU Effects" category). It auto-mirrors every visible control
  of the parent form as live particles - no setup code required. }
procedure Register;
begin
  RegisterComponents('GPU Effects', [TFormParticleizer]);
end;

end.

