using System;
using System.Diagnostics.CodeAnalysis;
using System.IO;
using AwA.Arc.Fonts;
using AwAUI;
using AwAUI.Graphics;
using AwAUI.Graphics.Text;
using AwAUI.iOS;
using AwAUI.Platform;
using AwAUI.Rhi.Metal;
using AwAUI.Text;
using AwAUI.UI;

namespace ArcPocket.iOS;

public static class Program
{
  [DynamicDependency(DynamicallyAccessedMemberTypes.All, typeof(AwAUISceneDelegate))]
  public static void Main(string[] args)
  {
    string initialPage = Environment.GetEnvironmentVariable("ARCPOCKET_PAGE") ?? "home";
    foreach (string argument in args)
    {
      if (argument.StartsWith("--page=", StringComparison.Ordinal))
      {
        initialPage = argument.Substring("--page=".Length);
      }
    }
    if (initialPage is not ("home" or "controls" or "motion" or "theme"))
    {
      throw new ArgumentException("Page must be home, controls, motion, or theme.");
    }
    IosApplication.Run(args, (IosPlatform platform) => Attach(platform, initialPage));
  }

  private static IDisposable Attach(IosPlatform platform, string initialPage)
  {
    RenderBackend renderer = MetalRenderer.Create(preferGpu: true);
    try
    {
      SystemFontProvider systemFonts = platform.GetService<SystemFontProvider>() ?? SystemFonts.Default;
      FontCollection fonts = new FontCollection { SystemFonts = systemFonts };
      fonts.UseArcFonts();
      DefaultTextEngine textEngine = new DefaultTextEngine(fonts);
      WindowOptions options = new WindowOptions { Title = "Arc Pocket" };
      WindowImpl window = platform.CreateWindow(options);
      SingleViewApplicationLifetime lifetime = new SingleViewApplicationLifetime(window, platform, renderer, textEngine);
      bool reported = false;
      lifetime.HostConfiguring = (UIHost host) =>
      {
        host.ClearColor = new Color(245, 246, 248, 255);
        host.FrameCompleted += (UIHost renderedHost) =>
        {
          if (reported || !renderedHost.LastFrame.Rendered)
          {
            return;
          }
          if (lifetime.MainView is not PocketView view) return;
          Thickness insets = renderedHost.Window.SafeAreaInsets;
          Rect header = view.HeaderBounds;
          Rect navigation = view.NavigationBounds;
          double height = renderedHost.Window.ClientSize.Height;
          if (insets.Top <= 0 || header.Height <= 0 || header.Top < insets.Top - 0.5 || navigation.Bottom > height - insets.Bottom - 8) return;
          string documents = Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments);
          Directory.CreateDirectory(documents);
          string signal = $"ARCPOCKET_READY page={initialPage} renderer={renderer.Name}";
          string safeArea = FormattableString.Invariant($"{{\"top\":{insets.Top},\"bottom\":{insets.Bottom},\"left\":{insets.Left},\"right\":{insets.Right},\"header_top\":{header.Top},\"navigation_bottom\":{navigation.Bottom},\"height\":{height}}}");
          File.WriteAllText(Path.Combine(documents, $"arc-pocket-safe-{initialPage}.json"), safeArea);
          File.WriteAllText(Path.Combine(documents, $"arc-pocket-ready-{initialPage}.txt"), signal);
          Console.WriteLine(signal);
          reported = true;
        };
      };
      lifetime.HostConfigured = (UIHost host) =>
      {
        if (lifetime.MainView is PocketView view)
        {
          view.SetSafeArea(host.Window.SafeAreaInsets);
          host.SafeAreaChanged += view.SetSafeArea;
          ISystemBarsService? systemBars = platform.GetService<ISystemBarsService>();
          systemBars?.SetStatusBarStyle(SystemBarStyle.DarkContent);
          view.AppearanceChanged = (bool dark) => systemBars?.SetStatusBarStyle(dark ? SystemBarStyle.LightContent : SystemBarStyle.DarkContent);
        }
      };
      PocketApp application = new PocketApp(initialPage);
      IDisposable session = lifetime.Attach(application);
      return new AppSession(session, renderer);
    }
    catch
    {
      renderer.Dispose();
      throw;
    }
  }

  private sealed class AppSession : IDisposable
  {
    private readonly IDisposable _session;
    private readonly RenderBackend _renderer;
    private bool _disposed;

    public AppSession(IDisposable session, RenderBackend renderer)
    {
      _session = session;
      _renderer = renderer;
    }

    public void Dispose()
    {
      if (_disposed)
      {
        return;
      }
      _disposed = true;
      try
      {
        _session.Dispose();
      }
      finally
      {
        _renderer.Dispose();
      }
    }
  }
}
