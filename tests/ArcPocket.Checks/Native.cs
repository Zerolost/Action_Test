using System.Reflection;
using System.Runtime.InteropServices;

namespace ArcPocket.Checks;

internal static class Native
{
  private static bool _installed;
  public static void InstallResolver()
  {
    if (_installed) return;
    _installed = true;
    NativeLibrary.SetDllImportResolver(typeof(Native).Assembly, Resolve);
  }

  private static IntPtr Resolve(string name, Assembly assembly, DllImportSearchPath? searchPath)
  {
    string[] candidates = name switch
    {
      "arc-check-harfbuzz" => OperatingSystem.IsMacOS()
        ? new string[] { "/opt/homebrew/opt/harfbuzz/lib/libharfbuzz.0.dylib", "/usr/local/opt/harfbuzz/lib/libharfbuzz.0.dylib", "libharfbuzz.0.dylib" }
        : new string[] { "libharfbuzz.so.0", "libharfbuzz.so" },
      "arc-check-freetype" => OperatingSystem.IsMacOS()
        ? new string[] { "/opt/homebrew/opt/freetype/lib/libfreetype.6.dylib", "/usr/local/opt/freetype/lib/libfreetype.6.dylib", "libfreetype.6.dylib" }
        : new string[] { "libfreetype.so.6", "libfreetype.so" },
      _ => Array.Empty<string>()
    };
    foreach (string candidate in candidates)
    {
      if (NativeLibrary.TryLoad(candidate, out IntPtr handle)) return handle;
    }
    if (candidates.Length > 0) throw new DllNotFoundException($"Required native library {name} unavailable; install harfbuzz and freetype");
    return IntPtr.Zero;
  }

  public static void CheckFt(int code, string operation) => Check.Require(code == 0, $"{operation} failed with FreeType error {code}");

  [StructLayout(LayoutKind.Sequential)]
  internal struct HbFeature { public uint Tag; public uint Value; public uint Start; public uint End; }
  [StructLayout(LayoutKind.Sequential)]
  internal struct HbInfo { public uint Codepoint; public uint Mask; public uint Cluster; public uint Var1; public uint Var2; }
  [StructLayout(LayoutKind.Sequential)]
  internal struct HbPosition { public int XAdvance; public int YAdvance; public int XOffset; public int YOffset; public uint Var; }
  [StructLayout(LayoutKind.Sequential)]
  internal struct FtVector { public long X; public long Y; }
  [StructLayout(LayoutKind.Sequential)]
  internal struct FtGeneric { public IntPtr Data; public IntPtr Finalizer; }
  [StructLayout(LayoutKind.Sequential)]
  internal struct FtBox { public long XMin; public long YMin; public long XMax; public long YMax; }
  [StructLayout(LayoutKind.Sequential)]
  internal struct FtFaceHeader
  {
    public long Faces; public long Index; public long Flags; public long StyleFlags; public long GlyphCount;
    public IntPtr FamilyName; public IntPtr StyleName;
    public int FixedSizes; public IntPtr AvailableSizes;
    public int CharmapCount; public IntPtr Charmaps;
    public FtGeneric Generic; public FtBox Box;
    public ushort Units; public short Ascender; public short Descender; public short Height;
    public short MaxAdvanceWidth; public short MaxAdvanceHeight; public short UnderlinePosition; public short UnderlineThickness;
    public IntPtr Glyph;
  }
  [StructLayout(LayoutKind.Sequential)]
  internal struct FtMetrics
  {
    public long Width; public long Height; public long HoriBearingX; public long HoriBearingY;
    public long HoriAdvance; public long VertBearingX; public long VertBearingY; public long VertAdvance;
  }
  [StructLayout(LayoutKind.Sequential)]
  internal struct FtBitmap
  {
    public uint Rows; public uint Width; public int Pitch; public IntPtr Buffer;
    public ushort Grays; public byte PixelMode; public byte PaletteMode; public IntPtr Palette;
  }
  [StructLayout(LayoutKind.Sequential)]
  internal struct FtOutline
  {
    public short ContourCount; public short PointCount; public IntPtr Points; public IntPtr Tags; public IntPtr Contours; public int Flags;
  }
  [StructLayout(LayoutKind.Sequential)]
  internal struct FtSlotHeader
  {
    public IntPtr Library; public IntPtr Face; public IntPtr Next; public uint GlyphIndex; public FtGeneric Generic;
    public FtMetrics Metrics; public long LinearHoriAdvance; public long LinearVertAdvance; public FtVector Advance;
    public uint Format; public FtBitmap Bitmap; public int BitmapLeft; public int BitmapTop; public FtOutline Outline;
  }
  [StructLayout(LayoutKind.Sequential)]
  internal struct FtOutlineFunctions
  {
    public IntPtr Move; public IntPtr Line; public IntPtr Conic; public IntPtr Cubic; public int Shift; public long Delta;
  }
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
  internal delegate int FtMove(ref FtVector to, IntPtr user);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
  internal delegate int FtLine(ref FtVector to, IntPtr user);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
  internal delegate int FtConic(ref FtVector control, ref FtVector to, IntPtr user);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
  internal delegate int FtCubic(ref FtVector first, ref FtVector second, ref FtVector to, IntPtr user);

  [DllImport("arc-check-freetype", CallingConvention = CallingConvention.Cdecl)]
  internal static extern int FT_Init_FreeType(out IntPtr library);
  [DllImport("arc-check-freetype", CallingConvention = CallingConvention.Cdecl)]
  internal static extern int FT_Done_FreeType(IntPtr library);
  [DllImport("arc-check-freetype", CallingConvention = CallingConvention.Cdecl)]
  internal static extern int FT_New_Memory_Face(IntPtr library, IntPtr data, long length, long index, out IntPtr face);
  [DllImport("arc-check-freetype", CallingConvention = CallingConvention.Cdecl)]
  internal static extern int FT_Done_Face(IntPtr face);
  [DllImport("arc-check-freetype", CallingConvention = CallingConvention.Cdecl)]
  internal static extern uint FT_Get_Char_Index(IntPtr face, ulong character);
  [DllImport("arc-check-freetype", CallingConvention = CallingConvention.Cdecl)]
  internal static extern int FT_Load_Glyph(IntPtr face, uint glyph, int flags);
  [DllImport("arc-check-freetype", CallingConvention = CallingConvention.Cdecl)]
  internal static extern int FT_Outline_Decompose(ref FtOutline outline, ref FtOutlineFunctions functions, IntPtr user);

  [DllImport("arc-check-harfbuzz", CallingConvention = CallingConvention.Cdecl)]
  internal static extern IntPtr hb_blob_create(IntPtr data, uint length, int mode, IntPtr userData, IntPtr destroy);
  [DllImport("arc-check-harfbuzz", CallingConvention = CallingConvention.Cdecl)]
  internal static extern void hb_blob_destroy(IntPtr blob);
  [DllImport("arc-check-harfbuzz", CallingConvention = CallingConvention.Cdecl)]
  internal static extern IntPtr hb_face_create(IntPtr blob, uint index);
  [DllImport("arc-check-harfbuzz", CallingConvention = CallingConvention.Cdecl)]
  internal static extern void hb_face_destroy(IntPtr face);
  [DllImport("arc-check-harfbuzz", CallingConvention = CallingConvention.Cdecl)]
  internal static extern IntPtr hb_font_create(IntPtr face);
  [DllImport("arc-check-harfbuzz", CallingConvention = CallingConvention.Cdecl)]
  internal static extern void hb_font_destroy(IntPtr font);
  [DllImport("arc-check-harfbuzz", CallingConvention = CallingConvention.Cdecl)]
  internal static extern void hb_ot_font_set_funcs(IntPtr font);
  [DllImport("arc-check-harfbuzz", CallingConvention = CallingConvention.Cdecl)]
  internal static extern void hb_font_set_scale(IntPtr font, int xScale, int yScale);
  [DllImport("arc-check-harfbuzz", CallingConvention = CallingConvention.Cdecl)]
  internal static extern IntPtr hb_buffer_create();
  [DllImport("arc-check-harfbuzz", CallingConvention = CallingConvention.Cdecl)]
  internal static extern void hb_buffer_destroy(IntPtr buffer);
  [DllImport("arc-check-harfbuzz", CallingConvention = CallingConvention.Cdecl, CharSet = CharSet.Unicode)]
  internal static extern void hb_buffer_add_utf16(IntPtr buffer, [MarshalAs(UnmanagedType.LPWStr)] string text, int length, uint itemOffset, int itemLength);
  [DllImport("arc-check-harfbuzz", CallingConvention = CallingConvention.Cdecl)]
  internal static extern void hb_buffer_set_direction(IntPtr buffer, int direction);
  [DllImport("arc-check-harfbuzz", CallingConvention = CallingConvention.Cdecl)]
  internal static extern void hb_buffer_guess_segment_properties(IntPtr buffer);
  [DllImport("arc-check-harfbuzz", CallingConvention = CallingConvention.Cdecl)]
  internal static extern void hb_buffer_set_language(IntPtr buffer, IntPtr language);
  [DllImport("arc-check-harfbuzz", CallingConvention = CallingConvention.Cdecl)]
  internal static extern IntPtr hb_language_from_string([MarshalAs(UnmanagedType.LPUTF8Str)] string language, int length);
  [DllImport("arc-check-harfbuzz", CallingConvention = CallingConvention.Cdecl)]
  internal static extern void hb_shape(IntPtr font, IntPtr buffer, [In] HbFeature[] features, uint count);
  [DllImport("arc-check-harfbuzz", CallingConvention = CallingConvention.Cdecl)]
  internal static extern IntPtr hb_buffer_get_glyph_infos(IntPtr buffer, out uint length);
  [DllImport("arc-check-harfbuzz", CallingConvention = CallingConvention.Cdecl)]
  internal static extern IntPtr hb_buffer_get_glyph_positions(IntPtr buffer, out uint length);
}
