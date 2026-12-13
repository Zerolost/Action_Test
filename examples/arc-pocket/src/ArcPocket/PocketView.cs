using System;
using System.Globalization;
using AwA.Arc;
using AwA.Arc.Mobile;
using AwA.Arc.Special;
using AwAUI;
using AwAUI.Platform;
using AwAUI.UI;
using MobileButton = AwA.Arc.Mobile.Button;
using MobileButtonVariant = AwA.Arc.Mobile.ButtonVariant;
using MobileSwitch = AwA.Arc.Mobile.Switch;
using UiText = AwAUI.UI.Text;

namespace ArcPocket;

public sealed partial class PocketView : Component
{
  private string _page;
  private bool _dark;
  private bool _reduceMotion;
  private bool _opaque;
  private bool _notifications = true;
  private bool _sheetOpen;
  private bool _flipped;
  private bool _orbPlaying = true;
  private int _count = 128;
  private int _clicks;
  private int _rating = 4;
  private double _volume = 42;
  private double _amount = 2;
  private string _name = "";
  private string _accent = "violet";
  private string _period = "week";
  private readonly Ref<Element> _scroll = new();
  private readonly Ref<Element> _header = new();
  private readonly Ref<Element> _navigation = new();
  private Thickness _insets;

  public PocketView(string initialPage = "home")
  {
    _page = initialPage is "controls" or "motion" or "theme" ? initialPage : "home";
  }

  public Action<bool>? AppearanceChanged { get; set; }
  public Rect HeaderBounds => _header.Current?.GetBoundingClientRect() ?? default;
  public Rect NavigationBounds => _navigation.Current?.GetBoundingClientRect() ?? default;

  public void SetSafeArea(Thickness insets)
  {
    if (_insets == insets) return;
    _insets = insets;
    Invalidate();
  }

  protected override void OnMount()
  {
    if (Root is UIRoot root)
    {
      ArcTheme.Attach(root);
      ApplyTheme();
    }
  }

  private void ApplyTheme()
  {
    ArcAccentPreset preset = _accent switch
    {
      "blue" => ArcAccentPreset.Blue,
      "green" => ArcAccentPreset.Green,
      "rose" => ArcAccentPreset.Rose,
      _ => ArcAccentPreset.Violet
    };
    ArcTheme.Apply(builder => builder.Dark(_dark).Accent(preset)
      .Motion(_reduceMotion ? ArcMotionLevel.Reduced : ArcMotionLevel.Full));
    AppearanceChanged?.Invoke(_dark);
    Invalidate();
  }

  private void Navigate(string page)
  {
    _page = page;
    _sheetOpen = false;
    Invalidate();
    Root?.RequestAfterLayout(() => _scroll.Current?.ScrollController.JumpTo(0, 0));
  }

  protected override Node Build()
  {
    Node page = _page switch
    {
      "controls" => BuildControls(),
      "motion" => BuildMotion(),
      "theme" => BuildTheme(),
      _ => BuildHome()
    };
    Div shell = new()
    {
      Id = "pocket-root",
      Class = "pocket" + (_dark ? " dark" : "") + (_opaque ? " opaque" : "") + (_reduceMotion ? " reduced" : ""),
      Style = FormattableString.Invariant($"padding: {_insets.Top}px {_insets.Right}px {_insets.Bottom}px {_insets.Left}px;"),
      Children =
      [
        new Div { Class = "ambient ambient-one" },
        new Div { Class = "ambient ambient-two" },
        BuildHeader(),
        new Div
        {
          Id = "pocket-scroll", Ref = _scroll, Key = _page,
          Class = "pocket-scroll",
          Children = [new Div { Class = "page-inner", Children = [page] }]
        },
        new Div
        {
          Ref = _navigation,
          Class = "nav-wrap",
          Style = FormattableString.Invariant($"bottom: {_insets.Bottom + 14}px; left: {_insets.Left + 16}px; right: {_insets.Right + 16}px;"),
          Children =
          [
            new GlassTabBar
            {
              Class = "pocket-nav",
              Label = "页面导航",
              ShowLabels = false,
              SelectedIndex = _page switch { "controls" => 1, "motion" => 2, "theme" => 3, _ => 0 },
              OnSelect = (_, tab) => Navigate(tab.Id),
              ReduceTransparency = _opaque,
              Tabs =
              [
                new GlassTab { Id = "home", Label = "精选", Icon = ArcIcons.LayoutGrid },
                new GlassTab { Id = "controls", Label = "控件", Icon = ArcIcons.SlidersHorizontal },
                new GlassTab { Id = "motion", Label = "动效", Icon = ArcIcons.Sparkles },
                new GlassTab { Id = "theme", Label = "主题", Icon = ArcIcons.Palette }
              ]
            }
          ]
        },
        new Sheet
        {
          Open = _sheetOpen,
          OpenChanged = value => { _sheetOpen = value; Invalidate(); },
          Title = "底部抽屉",
          Detents = [0.48, 0.78],
          Children =
          [
            new Div
            {
              Class = "sheet-body",
              Children =
              [
                Label("向下拖动即可收起", "section-title"),
                Label("支持拖拽调整高度，点击遮罩关闭。", "body-copy"),
                ActionButton("sheet-close", "收起", () => { _sheetOpen = false; Invalidate(); })
              ]
            }
          ]
        }
      ]
    };
    shell.Attributes["data-page"] = _page;
    shell.Attributes["data-theme"] = _dark ? "dark" : "light";
    shell.Attributes["data-motion"] = _reduceMotion ? "reduced" : "full";
    return shell;
  }

  private Node BuildHeader() => new Div
  {
    Ref = _header,
    Id = "pocket-header",
    Class = "topbar",
    Children =
    [
      new Div
      {
        Class = "brand",
        Children =
        [
          new Div { Class = "brand-mark glass", Children = [new AwAUI.UI.Svg(ArcIcons.Layers) { Class = "brand-icon" }] },
          Label("arc pocket", "brand-name")
        ]
      },
      Label("1.0", "muted tiny")
    ]
  };

  private static UiText Label(string text, string className = "") => new(text) { Class = className };

  private static Badge Tag(string text, BadgeVariant variant = BadgeVariant.Default) => new()
  {
    Variant = variant, Children = [Label(text)]
  };

  private static Div Row(params Node[] children) => new() { Class = "row", Children = [.. children] };

  private static Div Stack(params Node[] children) => new() { Class = "stack", Children = [.. children] };

  private static Div Section(string title, string caption, params Node[] children)
  {
    NodeList content =
    [
      new Div
      {
        Class = "section-heading",
        Children = [Label(title, "section-title")]
      }
    ];
    foreach (Node child in children)
    {
      content.Add(child);
    }
    return new Div { Class = "section glass", Children = content };
  }

  private static MobileButton ActionButton(string id, string title, Action action,
    MobileButtonVariant variant = MobileButtonVariant.Filled) => new()
  {
    Label = title, Variant = variant,
    OnClick = _ => action(),
    Rest = new AttributeDictionary { ["id"] = id }
  };

  private static string Number(double value) => value.ToString("0", CultureInfo.InvariantCulture);
}
