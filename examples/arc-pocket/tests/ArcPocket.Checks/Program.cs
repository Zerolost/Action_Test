using System.Globalization;
using AwA.Arc;
using AwAUI;
using AwAUI.Platform;
using AwAUI.UI;

namespace ArcPocket.Checks;

internal static class Program
{
  private static readonly (string Page, string Label)[] Pages = new (string, string)[]
  {
    ("home", "精选"), ("controls", "控件"), ("motion", "动效"), ("theme", "主题")
  };

  public static int Main(string[] args)
  {
    CultureInfo.DefaultThreadCurrentCulture = CultureInfo.InvariantCulture;
    CultureInfo.DefaultThreadCurrentUICulture = CultureInfo.InvariantCulture;
    string output = Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, "artifacts"));
    if (args.Length == 2 && args[0] is "--out" or "--output") output = Path.GetFullPath(args[1]);
    else if (args.Length != 0) { Console.Error.WriteLine("Usage: dotnet run --project tests/ArcPocket.Checks -- [--output artifacts/checks]"); return 1; }
    string testsRoot = LocateChecksRoot();
    string ciOutput = Path.GetFullPath(Path.Combine(testsRoot, "..", "..", "artifacts", "checks"));
    if (!output.StartsWith(testsRoot + Path.DirectorySeparatorChar, StringComparison.Ordinal) && output != ciOutput && !output.StartsWith(ciOutput + Path.DirectorySeparatorChar, StringComparison.Ordinal))
    {
      Console.Error.WriteLine("Output must be inside tests/ArcPocket.Checks or repository artifacts/checks");
      return 1;
    }
    Directory.CreateDirectory(output);
    CheckReport report = new(output);
    NativeTypography? typography = null;
    try
    {
      PocketApp.RegisterResources();
      report.Run("native-text-engine-and-CJK-fonts", () =>
      {
        typography = new NativeTypography();
        typography.ValidateText("Arc Pocket 精选控件动效主题名称减少动态效果透明度已点击通知数量音量");
      });
      NativeTypography native = typography ?? throw new CheckFailure("Typography initialization missing");
      Interactions(native, report);
      Matrix(native, report);
      report.Run("evidence-completeness", () =>
      {
        Check.Require(report.Checks.Count >= 12, "At least twelve meaningful checks required");
        Check.Equal(32, report.Screenshots.Count((Screenshot image) => !image.File.Contains("scrolled", StringComparison.Ordinal)), "Complete four-page, four-size, two-appearance matrix");
        Check.Require(report.PointerEvents > 100 && report.WheelEvents > 0 && report.KeyEvents > 0 && report.ImeCommits > 0, "Evidence must include real input events");
        Check.Require(native.ShapeCalls > 0 && native.OutlineCalls > 0, "HarfBuzz and FreeType must both actually execute");
      });
      report.Write("passed", null, native);
      typography.Dispose();
      Console.WriteLine($"PASS {report.Checks.Count} checks; {report.Screenshots.Count} PNGs; {Path.Combine(output, "summary.json")}");
      return 0;
    }
    catch (Exception error)
    {
      Console.Error.WriteLine(error);
      report.Write("failed", error, typography);
      typography?.Dispose();
      return 1;
    }
  }

  private static string LocateChecksRoot()
  {
    DirectoryInfo? directory = new(AppContext.BaseDirectory);
    while (directory is not null)
    {
      if (File.Exists(Path.Combine(directory.FullName, "ArcPocket.Checks.csproj"))) return directory.FullName;
      directory = directory.Parent;
    }
    throw new CheckFailure("Run from the built project; tests root cannot be located");
  }

  private static void Interactions(NativeTypography typography, CheckReport report)
  {
    using PocketHost host = new(typography, report);
    report.Run("initial-home-and-real-tabbar", () => host.Layout("home", "精选"));
    report.Run("native-safe-area-update-and-rotation", () =>
    {
      host.View.SetSafeArea(new Thickness(12, 62, 12, 34));
      host.Frame();
      Rect header = host.View.HeaderBounds;
      Rect navigation = host.View.NavigationBounds;
      Check.Require(header.Top >= 62 && header.Left >= 12 && header.Right <= host.Width - 12, $"Header must clear status and side insets: header={header}, navigation={navigation}, root={host.Id("pocket-root").GetBoundingClientRect()}");
      Check.Require(navigation.Bottom <= host.Height - 34 - 8, "Floating bar must clear the home indicator");
      host.View.SetSafeArea(new Thickness(32, 0, 32, 21));
      host.Frame();
      header = host.View.HeaderBounds;
      navigation = host.View.NavigationBounds;
      Check.Require(header.Left >= 32 && header.Right <= host.Width - 32, "Header must follow landscape side insets");
      Check.Require(navigation.Left >= 48 && navigation.Right <= host.Width - 48, "Floating bar must follow landscape side insets");
      host.View.SetSafeArea(Thickness.Zero);
      host.Frame();
      host.Layout("home", "精选");
    });
    report.Run("repeated-pointer-tab-navigation", () =>
    {
      for (int round = 0; round < 3; round++)
      {
        foreach ((string page, string label) in Pages) host.Go(page, label);
      }
      host.Go("home", "精选");
    });
    foreach ((string page, string id) in new (string, string)[] { ("controls", "open-controls"), ("motion", "open-motion"), ("theme", "open-theme") })
    {
      report.Run("home-shortcut-" + page, () =>
      {
        host.Go("home", "精选");
        host.ClickId(id);
        host.AssertPage(page, Pages.Single(((string Page, string Label) item) => item.Page == page).Label);
      });
    }
    report.Run("counter-increment-decrement-and-reset", () =>
    {
      host.Go("motion", "动效");
      Check.Equal("128", host.Id("counter-value").GetAttribute("data-value"), "Initial counter");
      for (int i = 0; i < 3; i++) host.ClickId("count-plus");
      Check.Equal("131", host.Id("counter-value").GetAttribute("data-value"), "Three pointer increments");
      host.ClickId("count-minus");
      Check.Equal("130", host.Id("counter-value").GetAttribute("data-value"), "Pointer decrement");
      host.Go("home", "精选");
      host.Go("motion", "动效");
      Check.Equal("130", host.Id("counter-value").GetAttribute("data-value"), "Counter survives navigation");
      host.ClickId("count-reset");
      Check.Equal("128", host.Id("counter-value").GetAttribute("data-value"), "Pointer reset");
    });
    report.Run("button-badge-state-and-disabled-hit", () =>
    {
      host.Go("controls", "控件");
      Check.Require(host.Id("page-controls").TextContent.Contains("已点击 0 次", StringComparison.Ordinal), "Initial click badge");
      host.ClickId("button-demo");
      host.ClickId("button-demo");
      Check.Require(host.Id("page-controls").TextContent.Contains("已点击 2 次", StringComparison.Ordinal), "Pointer clicks update badge");
      Element disabled = host.Id("disabled-demo");
      Check.Require(disabled.IsDisabled, "Disabled demo must expose disabled semantics");
      Point point = host.Reveal(() => host.Id("disabled-demo"), false);
      host.ClickPoint(point);
      Check.Require(host.Id("page-controls").TextContent.Contains("已点击 2 次", StringComparison.Ordinal), "Disabled button must not alter click count");
    });
    report.Run("sheet-open-close-and-restore-hit-testing", () =>
    {
      host.ClickId("sheet-open");
      Check.Equal(1, host.All((Element element) => element.GetAttribute("data-slot") == "arc-mobile-sheet-panel").Count, "One open sheet panel");
      Check.Equal("dialog", host.Slot("arc-mobile-sheet-panel").GetAttribute("role"), "Sheet dialog semantics");
      host.ClickId("sheet-close");
      host.Frame(40);
      Check.Equal(0, host.All((Element element) => element.GetAttribute("data-slot") == "arc-mobile-sheet-panel").Count, "Closed sheet must unmount");
      host.Go("home", "精选");
      host.Go("controls", "控件");
    });
    report.Run("text-field-pointer-focus-physical-keys-and-IME", () =>
    {
      host.ClickId("name-field");
      InputElement input = (InputElement)host.Id("name-field");
      Check.Equal("", input.Value, "Text field initial value");
      Check.Require(input.IsFocused && host.Window.HeadlessTextInput.Client is not null, "Pointer focus must attach IME");
      host.TypeKey(PhysicalKey.KeyA);
      host.TypeKey(PhysicalKey.KeyR);
      host.TypeKey(PhysicalKey.KeyC);
      Check.Equal("arc", ((InputElement)host.Id("name-field")).Value, "Physical key text");
      host.TypeKey(PhysicalKey.Backspace);
      Check.Equal("ar", ((InputElement)host.Id("name-field")).Value, "Backspace input editing");
      host.ComposeText("ce", "测");
      host.CommitText("试");
      Check.Equal("ar测试", ((InputElement)host.Id("name-field")).Value, "Native IME commit is reflected in controlled input");
      Check.Require(host.Id("page-controls").TextContent.Contains("ar测试", StringComparison.Ordinal), "Input callback must update displayed app state");
    });
    report.Run("text-clear-and-navigation-state", () =>
    {
      host.Click(() => host.Slot("arc-mobile-text-field-clear"));
      Check.Equal("", ((InputElement)host.Id("name-field")).Value, "Pointer clear button");
      host.CommitText("Arc");
      host.Go("home", "精选");
      host.Go("controls", "控件");
      Check.Equal("Arc", ((InputElement)host.Id("name-field")).Value, "Input state survives remount");
    });
    report.Run("notification-switch-round-trip", () =>
    {
      string? before = host.Id("notification-toggle").GetAttribute("aria-checked");
      Check.Equal("true", before, "Initial notifications");
      host.ClickId("notification-toggle");
      Check.Equal("false", host.Id("notification-toggle").GetAttribute("aria-checked"), "Notification switched off");
      host.ClickId("notification-toggle");
      Check.Equal(before, host.Id("notification-toggle").GetAttribute("aria-checked"), "Notification restored");
    });
    report.Run("scroll-reachability-and-slider-real-drag", () =>
    {
      Check.Equal("42", host.Slot("arc-mobile-touch-slider-control").GetAttribute("aria-valuenow"), "Initial volume");
      host.DragSlider(0.78);
      double value = double.Parse(host.Slot("arc-mobile-touch-slider-control").GetAttribute("aria-valuenow")!, CultureInfo.InvariantCulture);
      Check.Require(value is >= 77 and <= 79, $"Pointer drag must reach 78, got {value}");
      Check.Require(!host.Slot("arc-mobile-touch-slider-control").HasPointerCapture(1), "Pointer capture must release after drag");
      host.Reveal(() => host.Find((Element element) => element.GetAttribute("data-slot") == "arc-rating-star" && element.GetAttribute("aria-label") == "5 of 5", "last offscreen rating target"));
      Check.Require(host.Id("pocket-scroll").ScrollController.OffsetY > 0, "Offscreen controls must be reached by actual scrolling");
    });
    report.Run("slider-keyboard-endpoints-and-step", () =>
    {
      host.Click(() => host.Slot("arc-mobile-touch-slider-control"));
      host.TypeKey(PhysicalKey.Home);
      Check.Equal("0", host.Slot("arc-mobile-touch-slider-control").GetAttribute("aria-valuenow"), "Slider Home");
      host.TypeKey(PhysicalKey.End);
      Check.Equal("100", host.Slot("arc-mobile-touch-slider-control").GetAttribute("aria-valuenow"), "Slider End");
      host.TypeKey(PhysicalKey.ArrowLeft);
      Check.Equal("99", host.Slot("arc-mobile-touch-slider-control").GetAttribute("aria-valuenow"), "Slider one keyboard step");
    });
    report.Run("number-stepper-pointer-round-trip", () =>
    {
      Check.Equal("2", host.Slot("arc-mobile-number-stepper").GetAttribute("data-value"), "Initial quantity");
      host.Click(() => host.Slot("arc-mobile-number-stepper-increment"));
      Check.Equal("3", host.Slot("arc-mobile-number-stepper").GetAttribute("data-value"), "Quantity increment");
      host.Click(() => host.Slot("arc-mobile-number-stepper-decrement"));
      Check.Equal("2", host.Slot("arc-mobile-number-stepper").GetAttribute("data-value"), "Quantity decrement");
    });
    report.Run("rating-real-star-pointer-and-keyboard", () =>
    {
      Element Star(string label) => host.Find((Element element) => element.GetAttribute("data-slot") == "arc-rating-star" && element.GetAttribute("aria-label") == label, label);
      Check.Equal("true", Star("4 of 5").GetAttribute("aria-checked"), "Initial rating");
      host.Click(() => Star("5 of 5"));
      Check.Equal("true", Star("5 of 5").GetAttribute("aria-checked"), "Pointer changes rating");
      host.TypeKey(PhysicalKey.ArrowLeft);
      Check.Equal("true", Star("4 of 5").GetAttribute("aria-checked"), "Rating keyboard decrement");
      PocketHost.TouchTarget(Star("4 of 5"));
    });
    report.Run("bottom-navigation-after-deep-scroll", () =>
    {
      Check.Require(host.Id("pocket-scroll").ScrollController.OffsetY > 0, "Controls page must be scrolled");
      host.Go("home", "精选");
      Check.Require(host.Id("pocket-scroll").ScrollController.OffsetY <= 0.5, "New page resets scroll position");
      host.Go("controls", "控件");
      Check.Equal("Arc", ((InputElement)host.Id("name-field")).Value, "Form value still retained after deep scroll");
      Check.Require(host.Id("page-controls").TextContent.Contains("已点击 2 次", StringComparison.Ordinal), "Badge state survives navigation");
    });
    report.Run("dark-theme-round-trip-and-root-attachment", () =>
    {
      host.Go("theme", "主题");
      Check.Equal("false", host.Id("dark-toggle").GetAttribute("aria-checked"), "Initial light appearance");
      host.ClickId("dark-toggle");
      AssertTheme(host, true);
      host.Go("controls", "控件");
      Check.Equal("dark", host.Id("pocket-root").GetAttribute("data-theme"), "Dark persists across page navigation");
      host.Go("theme", "主题");
      host.ClickId("dark-toggle");
      AssertTheme(host, false);
    });
    report.Run("reduce-motion-state-and-theme-propagation", () =>
    {
      host.ClickId("motion-toggle");
      Check.Equal("true", host.Id("motion-toggle").GetAttribute("aria-checked"), "Reduce motion is on");
      Check.Equal(ArcMotionLevel.Reduced, ArcThemeManager.Peek().MotionLevel, "Arc motion state propagates");
      Check.Equal("reduced", host.Root.RootElement.GetAttribute("data-arc-motion"), "Root motion attribute");
      host.Go("motion", "动效");
      host.ClickId("count-plus");
      Check.Equal("129", host.Id("counter-value").GetAttribute("data-value"), "Reduced motion still preserves counter feedback");
      host.Go("theme", "主题");
      Check.Equal("true", host.Id("motion-toggle").GetAttribute("aria-checked"), "Reduce motion survives navigation");
    });
    report.Run("reduce-transparency-and-theme-reset", () =>
    {
      host.ClickId("transparency-toggle");
      Check.Equal("true", host.Id("transparency-toggle").GetAttribute("aria-checked"), "Reduce transparency is on");
      Check.Require((host.Id("pocket-root").GetAttribute("class") ?? "").Split(' ').Contains("opaque"), "Opaque surface class must apply");
      host.ClickId("dark-toggle");
      host.ClickId("accent-blue");
      Check.Equal("true", host.Id("accent-blue").GetAttribute("aria-pressed"), "Accent pointer selection");
      host.ClickId("theme-reset");
      AssertTheme(host, false);
      Check.Equal("false", host.Id("motion-toggle").GetAttribute("aria-checked"), "Reset motion preference");
      Check.Equal("false", host.Id("transparency-toggle").GetAttribute("aria-checked"), "Reset transparency preference");
      Check.Equal("true", host.Id("accent-violet").GetAttribute("aria-pressed"), "Reset violet accent");
      Check.Equal(ArcMotionLevel.Full, ArcThemeManager.Peek().MotionLevel, "Reset full motion");
      Check.Require(!(host.Id("pocket-root").GetAttribute("class") ?? "").Split(' ').Contains("opaque"), "Reset restores glass class");
    });
    report.Run("final-navigation-no-stale-overlays", () =>
    {
      foreach ((string page, string label) in Pages) { host.Go(page, label); host.Layout(page, label); }
      host.Go("home", "精选");
    });
  }

  private static void AssertTheme(PocketHost host, bool dark)
  {
    string appearance = dark ? "dark" : "light";
    Check.Equal(dark ? "true" : "false", host.Id("dark-toggle").GetAttribute("aria-checked"), "Dark switch state");
    Check.Equal(appearance, host.Id("pocket-root").GetAttribute("data-theme"), "App appearance attribute");
    Check.Equal(appearance, host.Root.RootElement.GetAttribute("data-arc-theme"), "ArcTheme attaches root");
    Check.Equal(dark ? ArcAppearance.Dark : ArcAppearance.Light, ArcThemeManager.Peek().Appearance, "Global appearance");
  }

  private static void Matrix(NativeTypography typography, CheckReport report)
  {
    (int Width, int Height)[] sizes = new (int, int)[] { (390, 844), (320, 568), (430, 932), (844, 390) };
    foreach ((int width, int height) in sizes)
    {
      foreach ((string page, string label) in Pages)
      {
        using PocketHost host = new(typography, report, page, width, height);
        byte[]? light = null;
        report.Run($"layout-{page}-{width}x{height}-light", () =>
        {
          host.Go(page, label);
          host.Layout(page, label);
          typography.ValidateText(host.Root.RootElement.TextContent);
          light = host.Capture($"{page}-{width}x{height}-light.png", page, "light");
          ReachPageEnd(host, page);
          if (width == 390 && height == 844) host.Capture($"{page}-{width}x{height}-light-scrolled.png", page, "light");
        });
        report.Run($"layout-{page}-{width}x{height}-dark", () =>
        {
          host.Go("theme", "主题");
          host.ClickId("dark-toggle");
          AssertTheme(host, true);
          host.Go(page, label);
          ScrollTop(host);
          host.Layout(page, label);
          typography.ValidateText(host.Root.RootElement.TextContent);
          byte[] dark = host.Capture($"{page}-{width}x{height}-dark.png", page, "dark");
          Check.Require(light is not null && light.Length == dark.Length, "Paired light screenshot required");
          int changed = 0;
          double lightSum = 0;
          double darkSum = 0;
          for (int i = 0; i < dark.Length; i += 4)
          {
            int a = light![i] + light[i + 1] + light[i + 2];
            int b = dark[i] + dark[i + 1] + dark[i + 2];
            lightSum += a;
            darkSum += b;
            if (Math.Abs(a - b) > 60) changed++;
          }
          Check.Require(changed > width * height / 10, "Dark appearance must materially change rendered pixels");
          Check.Require(lightSum > darkSum + width * height * 30, "Light appearance must have a brighter rendered surface");
          ReachPageEnd(host, page);
          host.Go("theme", "主题");
          host.ClickId("theme-reset");
          AssertTheme(host, false);
          host.Go(page, label);
          ScrollTop(host);
          host.Layout(page, label);
        });
      }
    }
  }

  private static void ScrollTop(PocketHost host)
  {
    for (int i = 0; i < 30 && host.Id("pocket-scroll").ScrollController.OffsetY > 0.5; i++) host.Wheel(-600);
    Check.Require(host.Id("pocket-scroll").ScrollController.OffsetY <= 0.5, "Top must be reachable with real scroll input");
  }

  private static void ReachPageEnd(PocketHost host, string page)
  {
    Element Resolve() => page switch
    {
      "controls" => host.Find((Element element) => element.GetAttribute("data-slot") == "arc-rating-star" && element.GetAttribute("aria-label") == "5 of 5", "last rating target"),
      "motion" => host.Id("orb-toggle"),
      "theme" => host.Id("theme-reset"),
      _ => host.Id("open-theme")
    };
    host.Reveal(Resolve);
    PocketHost.TouchTarget(Resolve());
    Rect bounds = Resolve().GetBoundingClientRect();
    Check.Require(bounds.Left >= -1 && bounds.Right <= host.Width + 1, "Reached control is not horizontally clipped");
    foreach ((string destination, string label) in Pages)
    {
      Element tab = host.Tab(label);
      Element? hit = host.Pipeline.HitTest(PocketHost.Center(tab.GetBoundingClientRect()));
      Check.Require(hit is not null && tab.IsInclusiveAncestorOf(hit), $"Bottom {destination} tab remains hit-testable after scroll");
    }
  }
}
