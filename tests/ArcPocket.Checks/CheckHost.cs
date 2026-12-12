using System.Globalization;
using System.Text.Json;
using AwA.Arc;
using AwAUI;
using AwAUI.Graphics;
using AwAUI.Headless;
using AwAUI.Imaging;
using AwAUI.Platform;
using AwAUI.Render;
using AwAUI.UI;

namespace ArcPocket.Checks;

internal sealed class CheckFailure : Exception
{
  public CheckFailure(string message) : base(message) { }
}

internal static class Check
{
  public static void Require(bool condition, string message)
  {
    if (!condition) throw new CheckFailure(message);
  }
  public static void Equal<T>(T expected, T actual, string message)
  {
    Require(EqualityComparer<T>.Default.Equals(expected, actual), $"{message}: expected {expected}, actual {actual}");
  }
}

internal sealed record CheckResult(string Name, string Status, double Milliseconds, string? Error);
internal sealed record Screenshot(string File, string Page, string Appearance, int Width, int Height, string Sha256);

internal sealed class CheckReport
{
  public List<CheckResult> Checks { get; } = new();
  public List<Screenshot> Screenshots { get; } = new();
  public List<string> Diagnostics { get; } = new();
  public int PointerEvents { get; set; }
  public int WheelEvents { get; set; }
  public int KeyEvents { get; set; }
  public int ImeCommits { get; set; }
  public string Output { get; }
  public CheckReport(string output) { Output = output; }

  public void Run(string name, Action action)
  {
    System.Diagnostics.Stopwatch timer = System.Diagnostics.Stopwatch.StartNew();
    try
    {
      action();
      Checks.Add(new CheckResult(name, "passed", timer.Elapsed.TotalMilliseconds, null));
      Console.WriteLine($"PASS {name}");
    }
    catch (Exception error)
    {
      Checks.Add(new CheckResult(name, "failed", timer.Elapsed.TotalMilliseconds, error.ToString()));
      throw;
    }
  }

  public void Write(string status, Exception? failure, NativeTypography? typography)
  {
    object summary = new
    {
      schemaVersion = 1,
      status,
      surface = "AwAUI HeadlessWindow + UIHost + SoftwareRenderBackend; not an iOS device test",
      textEngine = "DefaultTextEngine with native HarfBuzz shaping and FreeType outlines; no TestTextEngine",
      nativeFontFaces = typography?.FaceCount ?? 0,
      nativeShapeCalls = typography?.ShapeCalls ?? 0,
      nativeOutlineCalls = typography?.OutlineCalls ?? 0,
      pointerEvents = PointerEvents,
      wheelEvents = WheelEvents,
      keyEvents = KeyEvents,
      imeCommits = ImeCommits,
      checks = Checks,
      screenshots = Screenshots,
      diagnostics = Diagnostics,
      failure = failure?.ToString(),
      unverified = new string[] { "iOS installation/signing", "Metal rendering", "physical touch and system keyboard", "VoiceOver and Dynamic Type", "real safe-area insets", "animation performance and visual baseline review" }
    };
    Directory.CreateDirectory(Output);
    File.WriteAllText(Path.Combine(Output, "summary.json"), JsonSerializer.Serialize(summary, new JsonSerializerOptions { WriteIndented = true }));
  }
}

internal sealed class PocketHost : IDisposable
{
  private readonly CheckReport _report;
  private TimeSpan _inputTime;
  private readonly List<string> _errors = new();
  public HeadlessPlatform Platform { get; } = new() { DefaultScale = 1 };
  public HeadlessWindow Window { get; }
  public UIHost Host { get; }
  public ManualUIClock Clock { get; } = new();
  public SoftwareRenderBackend Backend { get; } = new();
  public RenderPipeline Pipeline => Host.Pipeline;
  public UIRoot Root => Host.Root;
  public PocketView View { get; }
  public int Width { get; }
  public int Height { get; }

  public PocketHost(NativeTypography typography, CheckReport report, string page = "home", int width = 390, int height = 844)
  {
    _report = report;
    Width = width;
    Height = height;
    ArcThemeManager.Apply(ArcThemeState.Default);
    Window = (HeadlessWindow)Platform.CreateWindow(new WindowOptions { Title = "ArcPocket checks", Size = new Size(width, height) });
    Host = new UIHost(Window, Backend, typography.Engine);
    Root.Clock = Clock;
    Root.Diagnostic += diagnostic =>
    {
      report.Diagnostics.Add(diagnostic.ToString());
      if (diagnostic.Severity == DiagnosticSeverity.Error) _errors.Add(diagnostic.ToString());
    };
    View = new PocketView(page);
    Host.Mount(View);
    Frame(30);
  }

  public void Frame(int count = 18)
  {
    for (int i = 0; i < count; i++)
    {
      Clock.Advance(Platform.FrameInterval);
      Host.RequestFrame();
      Platform.RunFrame();
    }
    Check.Require(_errors.Count == 0, string.Join("\n", _errors));
  }

  public List<Element> All(Func<Element, bool> predicate)
  {
    List<Element> result = new();
    void Walk(Element node)
    {
      if (predicate(node)) result.Add(node);
      foreach (Element child in node.Children) Walk(child);
    }
    Walk(Root.RootElement);
    return result;
  }

  public Element Find(Func<Element, bool> predicate, string description)
  {
    List<Element> matches = All(predicate);
    Check.Equal(1, matches.Count, $"Unique {description}");
    return matches[0];
  }

  public Element Id(string id) => Find((Element element) => element.Id == id, $"id={id}");
  public Element Slot(string slot) => Find((Element element) => element.GetAttribute("data-slot") == slot, $"slot={slot}");
  public Element Tab(string label) => Find((Element element) => element.GetAttribute("data-slot") == "arc-glass-tab-bar-tab" && element.GetAttribute("aria-label") == label, $"tab={label}");
  public static Point Center(Rect rect) => new(rect.Left + rect.Width / 2, rect.Top + rect.Height / 2);

  private bool TryPoint(Element element, bool requireHit, out Point point)
  {
    Rect bounds = element.GetBoundingClientRect();
    Rect clip = element.GetClippingRect();
    point = Center(bounds);
    if (!bounds.IsFinite || bounds.Width <= 0 || bounds.Height <= 0) return false;
    Rect nav = Slot("arc-glass-tab-bar").GetBoundingClientRect();
    float left = Math.Max(0, Math.Max(bounds.Left, clip.Left));
    float top = Math.Max(0, Math.Max(bounds.Top, clip.Top));
    float right = Math.Min(Width, Math.Min(bounds.Right, clip.Right));
    float bottom = Math.Min(Height, Math.Min(bounds.Bottom, clip.Bottom));
    if (Id("pocket-scroll").IsInclusiveAncestorOf(element)) bottom = Math.Min(bottom, nav.Top - 4);
    if (right - left < Math.Min(24, bounds.Width) || bottom - top < Math.Min(24, bounds.Height)) return false;
    foreach (float x in new float[] { 0.5f, 0.2f, 0.8f })
    {
      foreach (float y in new float[] { 0.5f, 0.2f, 0.8f })
      {
        Point candidate = new(left + (right - left) * x, top + (bottom - top) * y);
        Element? hit = Pipeline.HitTest(candidate);
        if (!requireHit || (hit is not null && element.IsInclusiveAncestorOf(hit)))
        {
          point = candidate;
          return true;
        }
      }
    }
    return false;
  }

  public Point Reveal(Func<Element> resolve, bool requireHit = true)
  {
    for (int i = 0; i < 65; i++)
    {
      Element element = resolve();
      if (TryPoint(element, requireHit, out Point point)) return point;
      Rect bounds = element.GetBoundingClientRect();
      Rect scroll = Id("pocket-scroll").GetBoundingClientRect();
      float delta = bounds.Top < scroll.Top + 12 ? -150 : 150;
      Wheel(delta);
    }
    throw new CheckFailure($"Control unreachable by real wheel input: {resolve().Id ?? resolve().GetAttribute("data-slot")}");
  }

  public void Wheel(float down)
  {
    Rect scroll = Id("pocket-scroll").GetBoundingClientRect();
    Point point = Center(scroll);
    Check.Require(point.X > 0 && point.X < Width && point.Y > 0 && point.Y < Height, "Wheel target is outside viewport");
    Window.TrackpadScroll(point, down, 0, ScrollPhase.Began, timestamp: NextTime());
    Window.TrackpadScroll(point, 0, 0, ScrollPhase.Ended, timestamp: NextTime());
    _report.WheelEvents += 2;
    Frame(12);
  }

  private TimeSpan NextTime()
  {
    _inputTime += TimeSpan.FromMilliseconds(16);
    return _inputTime;
  }

  public void Pointer(RawPointerEventType kind, Point point, PointerButtons changed, PointerButtons buttons)
  {
    Check.Require(point.X >= 0 && point.X < Width && point.Y >= 0 && point.Y < Height, "Refusing offscreen pointer dispatch");
    Window.SendPointer(new RawPointerEvent(kind, PointerType.Mouse, 1, point, changed, buttons, KeyModifiers.None, NextTime()));
    _report.PointerEvents++;
  }

  public void ClickPoint(Point point)
  {
    Pointer(RawPointerEventType.Move, point, PointerButtons.None, PointerButtons.None);
    Pointer(RawPointerEventType.Down, point, PointerButtons.Left, PointerButtons.Left);
    Pointer(RawPointerEventType.Up, point, PointerButtons.Left, PointerButtons.None);
    Frame();
  }

  public void Click(Func<Element> resolve) => ClickPoint(Reveal(resolve));
  public void ClickId(string id) => Click(() => Id(id));

  public void Go(string page, string label)
  {
    Element tab = Tab(label);
    Check.Require(TryPoint(tab, true, out Point point), $"Bottom tab {label} must remain visible without scrolling");
    TouchTarget(tab);
    ClickPoint(point);
    AssertPage(page, label);
  }

  public void AssertPage(string page, string label)
  {
    Check.Equal(page, Id("pocket-root").GetAttribute("data-page"), "Application page state");
    Check.Equal(1, All((Element element) => element.Id?.StartsWith("page-", StringComparison.Ordinal) == true).Count, "Exactly one page after navigation");
    Id("page-" + page);
    Check.Equal("true", Tab(label).GetAttribute("aria-selected"), "Active tab semantics");
    Check.Equal(1, All((Element element) => element.GetAttribute("data-slot") == "arc-glass-tab-bar-tab" && element.GetAttribute("aria-selected") == "true").Count, "Single selected tab");
  }

  public static void TouchTarget(Element element)
  {
    Rect bounds = element.BoundingRect;
    Check.Require(bounds.IsFinite && bounds.Width >= 43.5f && bounds.Height >= 43.5f, $"44px mobile target violated: {element.Id ?? element.GetAttribute("data-slot")} {bounds}");
  }

  public void TypeKey(PhysicalKey key, KeyModifiers modifiers = KeyModifiers.None)
  {
    Window.TypeKey(key, modifiers);
    _report.KeyEvents += 2;
    Frame(3);
  }

  public void CommitText(string text)
  {
    Window.TypeText(text);
    _report.ImeCommits++;
    Frame();
  }

  public void ComposeText(string preedit, string committed)
  {
    Window.HeadlessTextInput.Compose(preedit);
    Frame(3);
    InputElement input = (InputElement)Id("name-field");
    Check.Require(input.IsComposing, "IME preedit must be active");
    Window.HeadlessTextInput.CommitComposition(committed);
    _report.ImeCommits++;
    Frame();
    Check.Require(!((InputElement)Id("name-field")).IsComposing, "IME commit must end composition");
  }

  public void DragSlider(double fraction)
  {
    Reveal(() => Slot("arc-mobile-touch-slider-control"));
    Element control = Slot("arc-mobile-touch-slider-control");
    Element track = Slot("arc-mobile-touch-slider-track");
    Rect bounds = track.GetBoundingClientRect();
    Point start = new(bounds.Left + bounds.Width * 0.42f, Center(control.GetBoundingClientRect()).Y);
    Element? hit = Pipeline.HitTest(start);
    Check.Require(hit is not null && control.IsInclusiveAncestorOf(hit), "Slider starting point must hit actual slider");
    Pointer(RawPointerEventType.Down, start, PointerButtons.Left, PointerButtons.Left);
    for (int i = 1; i <= 8; i++)
    {
      double at = 0.42 + (fraction - 0.42) * i / 8;
      Point next = new(bounds.Left + bounds.Width * (float)at, start.Y);
      Pointer(RawPointerEventType.Move, next, PointerButtons.None, PointerButtons.Left);
      Frame(1);
    }
    Point end = new(bounds.Left + bounds.Width * (float)fraction, start.Y);
    Pointer(RawPointerEventType.Up, end, PointerButtons.Left, PointerButtons.None);
    Frame(24);
  }

  public byte[] Capture(string filename, string page, string appearance)
  {
    Frame(24);
    Bitmap bitmap = Window.Framebuffer ?? throw new CheckFailure("Headless framebuffer unavailable");
    Check.Equal(Width, bitmap.Width, "Framebuffer width");
    Check.Equal(Height, bitmap.Height, "Framebuffer height");
    byte[] rgba = bitmap.ToRgbaUnpremultiplied();
    int differing = 0;
    for (int i = 4; i < rgba.Length; i += 4)
    {
      if (rgba[i] != rgba[0] || rgba[i + 1] != rgba[1] || rgba[i + 2] != rgba[2]) differing++;
    }
    Check.Require(differing > Width * Height / 50, "Rendered output must not be a blank surface");
    string path = Path.Combine(_report.Output, filename);
    PngCodec.Save(bitmap, path);
    string sha = Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(File.ReadAllBytes(path))).ToLowerInvariant();
    _report.Screenshots.Add(new Screenshot(filename, page, appearance, Width, Height, sha));
    return rgba;
  }

  public void Layout(string page, string label)
  {
    AssertPage(page, label);
    Rect root = Id("pocket-root").GetBoundingClientRect();
    Check.Require(root.IsFinite && Math.Abs(root.Left) <= 1 && Math.Abs(root.Top) <= 1 && Math.Abs(root.Width - Width) <= 1 && Math.Abs(root.Height - Height) <= 1, $"Shell must fit viewport: {root}");
    Rect scroll = Id("pocket-scroll").GetBoundingClientRect();
    Check.Require(scroll.IsFinite && scroll.Width > 0 && scroll.Height > 0 && scroll.Left >= -1 && scroll.Right <= Width + 1 && scroll.Top >= -1 && scroll.Bottom <= Height + 1, $"Scroll container must be inside viewport: {scroll}");
    List<Element> tabs = All((Element element) => element.GetAttribute("data-slot") == "arc-glass-tab-bar-tab");
    Check.Equal(4, tabs.Count, "Official floating GlassTabBar has four buttons");
    Element bar = Slot("arc-glass-tab-bar");
    Rect floating = bar.GetBoundingClientRect();
    Check.Equal("true", bar.GetAttribute("data-compact"), "Floating bottom bar uses compact icon mode");
    Check.Require(floating.Left >= 12 && floating.Right <= Width - 12 && floating.Bottom <= Height - 8 && floating.Bottom >= Height - 80, $"Bar must float clear of the screen edges: {floating}");
    Check.Require(scroll.Bottom > floating.Top + 4, "Page must continue underneath the floating bottom bar");
    foreach (Element tab in tabs)
    {
      TouchTarget(tab);
      Check.Require(TryPoint(tab, true, out Point point), $"Tab remains hit-testable: {tab.TextContent}");
      Rect rect = tab.GetBoundingClientRect();
      Check.Require(rect.Left >= -1 && rect.Right <= Width + 1 && rect.Top >= -1 && rect.Bottom <= Height + 1, "Tab is clipped by viewport");
    }
    List<Element> visibleTargets = All((Element element) => element.GetAttribute("data-touch-target") == "44" && TryPoint(element, false, out Point point));
    foreach (Element target in visibleTargets) TouchTarget(target);
    foreach (Element element in All((Element candidate) => !candidate.IsTextNode && candidate.GetAttribute("data-slot") is "arc-mobile-button" or "arc-mobile-switch" or "arc-mobile-text-field-input" or "arc-mobile-touch-slider-control" or "arc-mobile-number-stepper-increment" or "arc-mobile-number-stepper-decrement"))
    {
      Rect rect = element.GetBoundingClientRect();
      Check.Require(rect.IsFinite && rect.Left >= -1 && rect.Right <= Width + 1, $"Interactive control overflows horizontally: {element.Id ?? element.GetAttribute("data-slot")} {rect}");
    }
  }

  public void Dispose()
  {
    Host.Dispose();
    Window.Close();
    Backend.Dispose();
    ArcThemeManager.Apply(ArcThemeState.Default);
  }
}
