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
          string documents = Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments);
          Directory.CreateDirectory(documents);
          string signal = $"ARCPOCKET_READY page={initialPage} renderer={renderer.Name}";
          File.WriteAllText(Path.Combine(documents, $"arc-pocket-ready-{initialPage}.txt"), signal);
          Console.WriteLine(signal);
          reported = true;
        };
      };
      lifetime.HostConfigured = (UIHost host) =>
      {
        if (lifetime.MainView is PocketView view)
        {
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
