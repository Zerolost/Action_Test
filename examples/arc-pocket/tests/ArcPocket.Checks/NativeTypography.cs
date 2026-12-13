using System.Numerics;
using System.Runtime.InteropServices;
using AwAUI;
using AwAUI.Graphics;
using AwAUI.Graphics.Text;
using AwAUI.Text;
using AwAUI.Text.OpenType;

namespace ArcPocket.Checks;

internal sealed class NativeTypography : FontManager, IDisposable
{
  private readonly FontCollection _fonts = new() { SystemFonts = SystemFonts.Default };
  private readonly Dictionary<FontFace, NativeFace> _faces = new(ReferenceEqualityComparer.Instance);
  private readonly object _gate = new();
  private readonly IntPtr _library;
  private long _shapeCalls;
  private bool _disposed;

  public NativeTypography()
  {
    Check.Require(IntPtr.Size == 8 && (OperatingSystem.IsMacOS() || OperatingSystem.IsLinux()), "Native typography requires LP64 macOS/Linux");
    Native.InstallResolver();
    Native.CheckFt(Native.FT_Init_FreeType(out _library), "FT_Init_FreeType");
    string fontPath = Path.Combine(AppContext.BaseDirectory, "Fonts", "NotoSans-Regular.ttf");
    Check.Require(File.Exists(fontPath), "Official Noto Sans fixture must be copied to output");
    _fonts.RegisterFile(fontPath);
    foreach (string generic in new string[] { "sans-serif", "system-ui", "ui-sans-serif", "serif", "monospace", "ui-monospace" })
    {
      _fonts.SetGenericFamily(generic, "Noto Sans");
    }
    Engine = new DefaultTextEngine(this, new NativeShaper());
  }

  public TextEngine Engine { get; }
  public int FaceCount { get { lock (_gate) return _faces.Count; } }
  public override IReadOnlyList<string> FamilyNames => _fonts.FamilyNames;
  public long ShapeCalls { get { lock (_gate) return _shapeCalls; } }
  public long OutlineCalls { get { lock (_gate) return _faces.Values.Sum((NativeFace face) => face.OutlineCalls); } }

  public override FontFace? Match(in FontQuery query) => Wrap(_fonts.Match(query));

  public override FontFace? Fallback(int codePoint, in FontQuery baseQuery, string? locale)
  {
    FontFace? face = Wrap(_fonts.Fallback(codePoint, baseQuery, locale));
    Check.Require(face is not null || codePoint < 32 || codePoint is 0x200B or 0x200C or 0x200D or 0xFE0F, $"Missing actual font glyph U+{codePoint:X}");
    return face;
  }

  public override FontRegistration Register(FontSource source, in FontDescriptor? overrideDescriptor = null) => _fonts.Register(source, overrideDescriptor);

  private FontFace? Wrap(FontFace? face)
  {
    lock (_gate)
    {
      ObjectDisposedException.ThrowIf(_disposed, this);
      if (face is null) return null;
      if (!_faces.TryGetValue(face, out NativeFace? wrapped))
      {
        Check.Require(face is OpenTypeFace, $"Unsupported font face {face.GetType().Name}; no synthetic visual fallback permitted");
        wrapped = new NativeFace((OpenTypeFace)face, _library, this);
        _faces.Add(face, wrapped);
      }
      return wrapped;
    }
  }

  public void ValidateText(string text)
  {
    FontQuery query = new(new string[] { "sans-serif" });
    FontFace primary = Match(query) ?? throw new CheckFailure("No primary font");
    foreach (System.Text.Rune rune in text.EnumerateRunes())
    {
      if (System.Text.Rune.IsWhiteSpace(rune) || System.Text.Rune.IsControl(rune)) continue;
      FontFace? face = primary.TryGetGlyph(rune.Value, out ushort glyph) && glyph != 0 ? primary : Fallback(rune.Value, query, "zh-Hans");
      Check.Require(face is not null && face.TryGetGlyph(rune.Value, out ushort actual) && actual != 0, $"Missing visible glyph U+{rune.Value:X}");
    }
  }

  public void Dispose()
  {
    lock (_gate)
    {
      if (_disposed) return;
      _disposed = true;
      foreach (NativeFace face in _faces.Values) face.Dispose();
      _faces.Clear();
      Native.CheckFt(Native.FT_Done_FreeType(_library), "FT_Done_FreeType");
    }
  }

  private sealed class NativeShaper : TextShaper
  {
    public override ShapedRun Shape(in ShapeRequest request)
    {
      NativeFace face = request.Face as NativeFace ?? throw new CheckFailure("HarfBuzz received a non-native face");
      lock (face.Owner._gate)
      {
        ObjectDisposedException.ThrowIf(face.Owner._disposed, face.Owner);
        return ShapeCore(request, face);
      }
    }

    private static ShapedRun ShapeCore(in ShapeRequest request, NativeFace face)
    {
      Check.Require(request.Variation.IsDefault, "Variable font axes need an explicit native implementation");
      face.Owner._shapeCalls++;
      string text = request.Text.ToString();
      IntPtr buffer = Native.hb_buffer_create();
      Check.Require(buffer != IntPtr.Zero, "hb_buffer_create failed");
      try
      {
        Native.hb_buffer_add_utf16(buffer, text, text.Length, (uint)request.Range.Start, request.Range.Length);
        Native.hb_buffer_set_direction(buffer, request.RightToLeft ? 5 : 4);
        if (!string.IsNullOrEmpty(request.Language)) Native.hb_buffer_set_language(buffer, Native.hb_language_from_string(request.Language, -1));
        Native.hb_buffer_guess_segment_properties(buffer);
        Native.HbFeature[] features = new Native.HbFeature[request.Features.Length];
        for (int i = 0; i < features.Length; i++)
        {
          features[i] = new Native.HbFeature { Tag = request.Features[i].Tag, Value = request.Features[i].Value, Start = 0, End = uint.MaxValue };
        }
        Native.hb_shape(face.HbFont, buffer, features, (uint)features.Length);
        IntPtr infos = Native.hb_buffer_get_glyph_infos(buffer, out uint count);
        IntPtr positions = Native.hb_buffer_get_glyph_positions(buffer, out uint positionCount);
        Check.Require(count == positionCount && count > 0, "HarfBuzz returned an invalid run");
        int n = checked((int)count);
        ushort[] glyphs = new ushort[n];
        int[] clusters = new int[n];
        Vector2[] advances = new Vector2[n];
        Vector2[] offsets = new Vector2[n];
        GlyphFlags[] flags = new GlyphFlags[n];
        float scale = face.Metrics.GetScale(request.Size);
        for (int i = 0; i < n; i++)
        {
          Native.HbInfo info = Marshal.PtrToStructure<Native.HbInfo>(infos + i * Marshal.SizeOf<Native.HbInfo>());
          Native.HbPosition position = Marshal.PtrToStructure<Native.HbPosition>(positions + i * Marshal.SizeOf<Native.HbPosition>());
          glyphs[i] = checked((ushort)info.Codepoint);
          clusters[i] = checked((int)info.Cluster);
          advances[i] = new Vector2(position.XAdvance * scale, -position.YAdvance * scale);
          offsets[i] = new Vector2(position.XOffset * scale, -position.YOffset * scale);
        }
        return new ShapedRun(face, request.Size, request.Range, request.RightToLeft, glyphs, clusters, advances, offsets, flags);
      }
      finally
      {
        Native.hb_buffer_destroy(buffer);
      }
    }
  }

  private sealed class NativeFace : FontFace, IDisposable
  {
    private readonly OpenTypeFace _original;
    private readonly GCHandle _dataHandle;
    private readonly IntPtr _ftFace;
    private readonly IntPtr _hbFace;
    private readonly IntPtr _hbBlob;
    private bool _disposed;

    public NativeFace(OpenTypeFace original, IntPtr library, NativeTypography owner)
    {
      _original = original;
      Owner = owner;
      byte[] data = BuildSfnt(original);
      _dataHandle = GCHandle.Alloc(data, GCHandleType.Pinned);
      Native.CheckFt(Native.FT_New_Memory_Face(library, _dataHandle.AddrOfPinnedObject(), data.LongLength, 0, out _ftFace), "FT_New_Memory_Face");
      _hbBlob = Native.hb_blob_create(_dataHandle.AddrOfPinnedObject(), (uint)data.Length, 0, IntPtr.Zero, IntPtr.Zero);
      _hbFace = Native.hb_face_create(_hbBlob, 0);
      HbFont = Native.hb_font_create(_hbFace);
      Check.Require(_hbBlob != IntPtr.Zero && _hbFace != IntPtr.Zero && HbFont != IntPtr.Zero, "HarfBuzz font allocation failed");
      Native.hb_ot_font_set_funcs(HbFont);
      int units = checked((int)Metrics.UnitsPerEm);
      Native.hb_font_set_scale(HbFont, units, units);
    }

    public NativeTypography Owner { get; }
    public IntPtr HbFont { get; }
    public long OutlineCalls { get; private set; }
    public override FontDescriptor Descriptor => _original.Descriptor;
    public override FontMetrics Metrics => _original.Metrics;
    public override int GlyphCount => _original.GlyphCount;
    public override OutlineFormat OutlineFormat => _original.OutlineFormat;
    public override IReadOnlyList<VariationAxis> Axes => Array.Empty<VariationAxis>();
    public override ReadOnlyMemory<byte> GetTable(uint tag) => _original.GetTable(tag);
    public override int GetAdvance(ushort glyph) => _original.GetAdvance(glyph);
    public override int GetKerning(ushort left, ushort right) => _original.GetKerning(left, right);
    public override GlyphImage? GetColorGlyph(ushort glyph, float size) => null;
    public override bool TryGetGlyphBounds(ushort glyph, out Rect bounds) => _original.TryGetGlyphBounds(glyph, out bounds);

    public override bool TryGetGlyph(int codePoint, out ushort glyph)
    {
      lock (Owner._gate)
      {
        ObjectDisposedException.ThrowIf(_disposed || Owner._disposed, this);
        uint nativeGlyph = Native.FT_Get_Char_Index(_ftFace, checked((ulong)codePoint));
        glyph = checked((ushort)nativeGlyph);
        return glyph != 0;
      }
    }

    public override bool GetOutline(ushort glyph, in FontVariation variation, PathBuilder sink, in Matrix3x2 transform)
    {
      lock (Owner._gate)
      {
        ObjectDisposedException.ThrowIf(_disposed || Owner._disposed, this);
        return GetOutlineCore(glyph, variation, sink, transform);
      }
    }

    private bool GetOutlineCore(ushort glyph, in FontVariation variation, PathBuilder sink, in Matrix3x2 transform)
    {
      Check.Require(variation.IsDefault, "FreeType variation axes are not supported in this acceptance runner");
      OutlineCalls++;
      Native.CheckFt(Native.FT_Load_Glyph(_ftFace, glyph, 11), "FT_Load_Glyph");
      Native.FtFaceHeader face = Marshal.PtrToStructure<Native.FtFaceHeader>(_ftFace);
      Native.FtSlotHeader slot = Marshal.PtrToStructure<Native.FtSlotHeader>(face.Glyph);
      Native.FtOutline outline = slot.Outline;
      if (outline.PointCount == 0) return true;
      Check.Require(slot.Format == 0x6F75746C, "FreeType returned a non-outline glyph");
      Matrix3x2 matrix = transform;
      bool open = false;
      Point Convert(Native.FtVector vector)
      {
        Vector2 converted = Vector2.Transform(new Vector2(vector.X, -vector.Y), matrix);
        return new Point(converted.X, converted.Y);
      }
      Native.FtMove move = (ref Native.FtVector to, IntPtr user) =>
      {
        if (open) sink.Close();
        sink.MoveTo(Convert(to));
        open = true;
        return 0;
      };
      Native.FtLine line = (ref Native.FtVector to, IntPtr user) => { sink.LineTo(Convert(to)); return 0; };
      Native.FtConic conic = (ref Native.FtVector control, ref Native.FtVector to, IntPtr user) => { sink.QuadTo(Convert(control), Convert(to)); return 0; };
      Native.FtCubic cubic = (ref Native.FtVector first, ref Native.FtVector second, ref Native.FtVector to, IntPtr user) => { sink.CubicTo(Convert(first), Convert(second), Convert(to)); return 0; };
      Native.FtOutlineFunctions functions = new()
      {
        Move = Marshal.GetFunctionPointerForDelegate(move),
        Line = Marshal.GetFunctionPointerForDelegate(line),
        Conic = Marshal.GetFunctionPointerForDelegate(conic),
        Cubic = Marshal.GetFunctionPointerForDelegate(cubic)
      };
      Native.CheckFt(Native.FT_Outline_Decompose(ref outline, ref functions, IntPtr.Zero), "FT_Outline_Decompose");
      if (open) sink.Close();
      GC.KeepAlive(move);
      GC.KeepAlive(line);
      GC.KeepAlive(conic);
      GC.KeepAlive(cubic);
      return true;
    }

    private static byte[] BuildSfnt(OpenTypeFace face)
    {
      uint[] tags = face.TableTags.OrderBy((uint tag) => tag).ToArray();
      int cursor = 12 + tags.Length * 16;
      int length = cursor;
      foreach (uint tag in tags) length += (face.GetTable(tag).Length + 3) & ~3;
      byte[] data = new byte[length];
      void U16(int offset, ushort value) => System.Buffers.Binary.BinaryPrimitives.WriteUInt16BigEndian(data.AsSpan(offset, 2), value);
      void U32(int offset, uint value) => System.Buffers.Binary.BinaryPrimitives.WriteUInt32BigEndian(data.AsSpan(offset, 4), value);
      U32(0, face.OutlineFormat is OutlineFormat.Cff or OutlineFormat.Cff2 ? 0x4F54544Fu : 0x00010000u);
      U16(4, checked((ushort)tags.Length));
      int power = 1;
      int selector = 0;
      while (power * 2 <= tags.Length) { power *= 2; selector++; }
      U16(6, checked((ushort)(power * 16)));
      U16(8, checked((ushort)selector));
      U16(10, checked((ushort)(tags.Length * 16 - power * 16)));
      for (int i = 0; i < tags.Length; i++)
      {
        ReadOnlyMemory<byte> table = face.GetTable(tags[i]);
        table.Span.CopyTo(data.AsSpan(cursor));
        int padded = (table.Length + 3) & ~3;
        uint checksum = 0;
        for (int j = 0; j < padded; j += 4) checksum = unchecked(checksum + System.Buffers.Binary.BinaryPrimitives.ReadUInt32BigEndian(data.AsSpan(cursor + j, 4)));
        U32(12 + i * 16, tags[i]);
        U32(16 + i * 16, checksum);
        U32(20 + i * 16, checked((uint)cursor));
        U32(24 + i * 16, checked((uint)table.Length));
        cursor += padded;
      }
      return data;
    }

    public void Dispose()
    {
      lock (Owner._gate)
      {
        if (_disposed) return;
        _disposed = true;
        Native.hb_font_destroy(HbFont);
        Native.hb_face_destroy(_hbFace);
        Native.hb_blob_destroy(_hbBlob);
        Native.CheckFt(Native.FT_Done_Face(_ftFace), "FT_Done_Face");
        _dataHandle.Free();
      }
    }
  }
}
