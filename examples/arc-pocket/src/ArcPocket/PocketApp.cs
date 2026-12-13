using System;
using System.IO;
using AwA.Arc;
using AwA.Arc.Mobile;
using AwA.Arc.Special;
using AwAUI;
using AwAUI.UI;

namespace ArcPocket;

public sealed class PocketApp : Application
{
  private readonly string _initialPage;

  public PocketApp(string initialPage = "home")
  {
    _initialPage = initialPage;
  }

  public static void RegisterResources()
  {
    ArcControls.Register();
    ArcMobileControls.Register();
    ArcSpecialControls.Register();
    ArcTheme.Register();
    using Stream resource = typeof(PocketApp).Assembly.GetManifestResourceStream("ArcPocket.Styles.pocket.css")
      ?? throw new InvalidOperationException("Missing pocket.css");
    using StreamReader reader = new(resource);
    AppStyleSheets.Register(reader.ReadToEnd(), "arc-pocket");
  }

  public override void Initialize() => RegisterResources();

  public override void OnFrameworkInitializationCompleted()
  {
    if (Lifetime is SingleViewApplicationLifetime singleView)
    {
      singleView.MainView = new PocketView(_initialPage);
    }
  }
}
