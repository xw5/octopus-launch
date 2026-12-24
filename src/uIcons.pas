unit uIcons;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Windows, Classes, Generics.Collections, Graphics;

type
  TBuiltInKind = (bkUrl, bkDir, bkApp);

  TIconCache = specialize TDictionary<string, HICON>;
  TIconPair = specialize TPair<string, HICON>;

// 取软件 exe 图标句柄（带缓存），调用方仅绘制、不销毁句柄
function GetAppIcon(const APath: string): HICON;
// 直接在 DC 上绘制内置图标（网址/目录/程序兜底）
procedure DrawBuiltInIcon(DC: HDC; Kind: TBuiltInKind; const R: TRect);
// 程序退出时统一释放缓存图标
procedure FreeIconCache;

implementation

uses
  ShellApi;

var
  IconCache: TIconCache;

function GetAppIcon(const APath: string): HICON;
var
  Key: string;
  Info: TSHFileInfoW;
  Flags: UINT;
  WPath: UnicodeString;
begin
  Result := 0;
  if APath = '' then Exit;
  Key := LowerCase(ExpandUNCFileName(APath));
  if IconCache.TryGetValue(Key, Result) and (Result <> 0) then
    Exit;

  // objfpc 模式下 string 是 UTF-8 AnsiString；W 版 API 必须先转成 UnicodeString，
  // 直接 PWideChar(APath) 会把 UTF-8 字节重解释成 UTF-16，路径找不到只能拿到白页图标
  WPath := UnicodeString(APath);
  Flags := SHGFI_ICON or SHGFI_LARGEICON;
  if SHGetFileInfoW(PWideChar(WPath), 0, Info, SizeOf(Info), Flags) <> 0 then
    Result := Info.hIcon
  else
  begin
    // 文件不存在时用文件属性兜底拿通用图标
    WPath := UnicodeString(ExtractFileName(APath));
    Flags := SHGFI_ICON or SHGFI_LARGEICON or SHGFI_USEFILEATTRIBUTES;
    if SHGetFileInfoW(PWideChar(WPath), FILE_ATTRIBUTE_NORMAL,
      Info, SizeOf(Info), Flags) <> 0 then
      Result := Info.hIcon;
  end;
  if Result <> 0 then
    IconCache.AddOrSetValue(Key, Result);
end;

procedure DrawGlobe(DC: HDC; const R: TRect);
var
  C: TCanvas;
  cx, cy, rx, ry: Integer;
  SavedDC: HDC;
begin
  // 保存/恢复完整 DC 状态，防止画笔/画刷/背景模式污染调用方画布
  SavedDC := SaveDC(DC);
  C := TCanvas.Create;
  try
    C.Handle := DC;
    cx := (R.Left + R.Right) div 2;
    cy := (R.Top + R.Bottom) div 2;
    rx := (R.Right - R.Left) div 2;
    ry := (R.Bottom - R.Top) div 2;
    C.Pen.Color := RGB(100, 190, 230);
    C.Pen.Width := 2;
    C.Brush.Style := bsClear;
    C.Ellipse(cx - rx, cy - ry, cx + rx, cy + ry);
    C.Ellipse(cx - rx div 3, cy - ry, cx + rx div 3, cy + ry);
    C.MoveTo(R.Left, cy);
    C.LineTo(R.Right, cy);
    C.Handle := 0;
  finally
    C.Free;
    RestoreDC(DC, SavedDC);
  end;
end;

procedure DrawFolder(DC: HDC; const R: TRect);
var
  C: TCanvas;
  W, H: Integer;
  SavedDC: HDC;
  Pts: array[0..6] of TPoint;
begin
  SavedDC := SaveDC(DC);
  C := TCanvas.Create;
  try
    C.Handle := DC;
    W := R.Right - R.Left;
    H := R.Bottom - R.Top;
    // 单一多边形画文件夹轮廓：左上标签与主体连成一体，不再出现独立小方框
    Pts[0] := Point(R.Left + W * 2 div 20, R.Top + H * 5 div 20);
    Pts[1] := Point(R.Left + W * 2 div 20, R.Top + H * 3 div 20);
    Pts[2] := Point(R.Left + W * 8 div 20, R.Top + H * 3 div 20);
    Pts[3] := Point(R.Left + W * 10 div 20, R.Top + H * 5 div 20);
    Pts[4] := Point(R.Left + W * 18 div 20, R.Top + H * 5 div 20);
    Pts[5] := Point(R.Left + W * 18 div 20, R.Top + H * 17 div 20);
    Pts[6] := Point(R.Left + W * 2 div 20, R.Top + H * 17 div 20);
    C.Brush.Style := bsSolid;
    C.Brush.Color := RGB(240, 190, 80);
    C.Pen.Color := RGB(205, 155, 55);
    C.Pen.Width := 1;
    C.Polygon(Pts);
    C.Handle := 0;
  finally
    C.Free;
    RestoreDC(DC, SavedDC);
  end;
end;

procedure DrawAppFallback(DC: HDC; const R: TRect);
var
  C: TCanvas;
  SavedDC: HDC;
  X1, Y1, X2, Y2: Integer;
begin
  SavedDC := SaveDC(DC);
  C := TCanvas.Create;
  try
    C.Handle := DC;
    X1 := R.Left + 2;
    Y1 := R.Top + 3;
    X2 := R.Right - 2;
    Y2 := R.Bottom - 2;
    C.Pen.Color := RGB(120, 200, 230);
    C.Pen.Width := 2;
    C.Brush.Style := bsClear;
    C.RoundRect(X1, Y1, X2, Y2, 4, 4);
    C.MoveTo(X1, Y1 + 4);
    C.LineTo(X2, Y1 + 4);
    C.Handle := 0;
  finally
    C.Free;
    RestoreDC(DC, SavedDC);
  end;
end;

procedure DrawBuiltInIcon(DC: HDC; Kind: TBuiltInKind; const R: TRect);
begin
  case Kind of
    bkUrl: DrawGlobe(DC, R);
    bkDir: DrawFolder(DC, R);
    bkApp: DrawAppFallback(DC, R);
  end;
end;

procedure FreeIconCache;
var
  Pair: TIconPair;
begin
  for Pair in IconCache do
    if Pair.Value <> 0 then
      DestroyIcon(Pair.Value);
  IconCache.Clear;
end;

initialization
  IconCache := TIconCache.Create;

finalization
  FreeIconCache;
  IconCache.Free;

end.
