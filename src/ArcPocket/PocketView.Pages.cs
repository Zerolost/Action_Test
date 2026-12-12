using AwA.Arc;
using AwA.Arc.Mobile;
using AwA.Arc.Special;
using AwAUI.UI;
using MobileButton = AwA.Arc.Mobile.Button;
using MobileButtonVariant = AwA.Arc.Mobile.ButtonVariant;
using MobileCheckbox = AwA.Arc.Mobile.Checkbox;
using MobileSwitch = AwA.Arc.Mobile.Switch;

namespace ArcPocket;

public sealed partial class PocketView
{
  private Node BuildHome() => new Div
  {
    Id = "page-home", Class = "page-stack",
    Children =
    [
      Label("组件示例", "page-title"),
      new Div
      {
        Class = "hero glass",
        Children =
        [
          Row(Label("计数与进度", "section-title"), Tag("Arc", BadgeVariant.Secondary)),
          new Div
          {
            Class = "hero-display",
            Children =
            [
              new Div
              {
                Class = "hero-number",
                Children = [Label("计数", "muted"), new AnimatedCounter { Value = _count, Class = "large-counter" }]
              },
              new ProgressRing { Value = _volume, Size = 100, ShowValue = true, Label = "完成度", Class = "hero-ring" }
            ]
          },
          ActionButton("open-motion", "动画示例", () => Navigate("motion"), MobileButtonVariant.Tinted)
        ]
      },
      new Div
      {
        Class = "quick-grid",
        Children =
        [
          QuickLink("open-controls", "controls", "基础控件", "输入与选择", ArcIcons.SlidersHorizontal),
          QuickLink("open-theme", "theme", "外观设置", "颜色与辅助功能", ArcIcons.Palette)
        ]
      },
      Section("柱状图", "BarChart · Segmented",
        new Segmented
        {
          Value = _period,
          ValueChanged = value => { _period = value; Invalidate(); },
          Items = [new SegmentedItem("week", "本周"), new SegmentedItem("month", "本月")]
        },
        new BarChart
        {
          Data = _period == "week"
            ? [new ChartDatum("一", 28), new ChartDatum("二", 46), new ChartDatum("三", 38), new ChartDatum("四", 72), new ChartDatum("五", 58), new ChartDatum("六", 86), new ChartDatum("日", 64)]
            : [new ChartDatum("1周", 180), new ChartDatum("2周", 240), new ChartDatum("3周", 195), new ChartDatum("4周", 310)],
          Height = 162, ShowFrame = false, ShowHeadline = false, ShowAverage = false,
          ShowLegend = false, ShowYAxis = false, ShowValueLabels = false,
          Class = "pocket-chart"
        }),
      Label("图表数据仅供演示", "footer-note")
    ]
  };

  private Node QuickLink(string id, string page, string title, string subtitle, AwAUI.Svg.SvgDocument icon) => new MobileButton
  {
    Variant = MobileButtonVariant.Plain, Class = "quick-link glass",
    OnClick = _ => Navigate(page), Rest = new AttributeDictionary { ["id"] = id },
    Children =
    [
      new AwAUI.UI.Svg(icon) { Class = "quick-icon" },
      Stack(Label(title, "quick-title"), Label(subtitle, "muted tiny"))
    ]
  };

  private Node BuildControls() => new Div
  {
    Id = "page-controls", Class = "page-stack",
    Children =
    [
      Label("基础控件", "page-title"),
      Section("按钮与反馈", "Mobile.Button · Badge",
        Row(ActionButton("button-demo", "点击计数", () => { _clicks++; Invalidate(); }),
          ActionButton("sheet-open", "底部抽屉", () => { _sheetOpen = true; Invalidate(); }, MobileButtonVariant.Tinted)),
        Row(new MobileButton { Label = "不可用", Disabled = true, Rest = new AttributeDictionary { ["id"] = "disabled-demo" } },
          Tag($"已点击 {_clicks} 次", BadgeVariant.Success))),
      Section("文本输入", "TextField · Switch",
        new TextField
        {
          Id = "name-field", Label = "名称", Placeholder = "输入名称", Value = _name, Clearable = true,
          ValueChanged = value => { _name = value; Invalidate(); }
        },
        Label(_name.Length == 0 ? "尚未输入" : $"当前输入：{_name}", "input-greeting"),
        new MobileSwitch
        {
          Id = "notification-toggle", Label = "通知", Checked = _notifications,
          CheckedChanged = value => { _notifications = value; Invalidate(); }
        }),
      Section("数值输入", "TouchSlider · NumberStepper",
        new TouchSlider
        {
          Label = "音量", Value = _volume, ShowValue = true,
          ValueChanged = value => { _volume = value; Invalidate(); }
        },
        new NumberStepper
        {
          Label = "数量", Value = _amount, Min = 0, Max = 10,
          ValueChanged = value => { _amount = value; Invalidate(); }
        },
        new ProgressRing { Value = _volume, Size = 68, ShowValue = true, Label = "实时进度", Class = "small-ring" }),
      Section("选择与展开", "Checkbox · Rating · Accordion",
        new MobileCheckbox { Label = "多选项", DefaultChecked = true },
        new Rating { Value = _rating, ValueChanged = value => { _rating = value; Invalidate(); }, Size = ControlSize.Large, Class = "pocket-rating" },
        new Accordion
        {
          Children =
          [
            new AccordionItem { Value = "native", Title = "界面实现", Children = [Label("使用 AwAUI 渲染器和 AwA.Arc 控件。", "body-copy")] },
            new AccordionItem { Value = "install", Title = "安装方式", Children = [Label("未签名 IPA 需用证书和描述文件重新签名后安装。", "body-copy")] }
          ]
        }),
      Label("设置在本次运行中有效", "footer-note")
    ]
  };
}
