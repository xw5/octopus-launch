unit uFavicons;

{$mode objfpc}{$H+}

interface

uses
  Windows, SysUtils, Classes;

// 取网址对应站点的图标（异步下载并缓存到磁盘）。
// 已缓存时立即返回 HICON；未缓存时返回 0 并在后台抓取，抓取完成后
// FaviconCacheVersion 自增，菜单可据此刷新。调用方仅绘制，不释放句柄。
function GetUrlIcon(const AUrl: string): HICON;
function FaviconCacheVersion: Integer;

implementation

uses
  StrUtils, Generics.Collections, uConfig;

const
  USER_AGENT = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 ' +
               '(KHTML, like Gecko) Chrome/120.0 Safari/537.36';
  INTERNET_OPEN_TYPE_PRECONFIG = 0;
  INTERNET_OPTION_CONNECT_TIMEOUT = 2;
  INTERNET_OPTION_SEND_TIMEOUT = 5;
  INTERNET_OPTION_RECEIVE_TIMEOUT = 6;
  INTERNET_FLAG_RELOAD = $80000000;
  INTERNET_FLAG_NO_CACHE_WRITE = $04000000;
  INTERNET_FLAG_NO_UI = $00000200;
  INTERNET_FLAG_SECURE = $00800000;
  HTTP_QUERY_STATUS_CODE = 19;
  HTTP_QUERY_FLAG_NUMBER = $20000000;

type
  TGdiplusStartupInput = record
    GdiplusVersion: DWORD;
    DebugEventCallback: Pointer;
    SuppressBackgroundThread: BOOL;
    SuppressExternalCodecs: BOOL;
  end;

function InternetOpenW(lpszAgent: PWideChar; dwAccessType: DWORD;
  lpszProxy, lpszProxyBypass: PWideChar; dwFlags: DWORD): Pointer; stdcall;
  external 'wininet.dll';
function InternetSetOptionW(hInternet: Pointer; dwOption: DWORD;
  lpBuffer: Pointer; dwBufferLength: DWORD): BOOL; stdcall;
  external 'wininet.dll';
function InternetOpenUrlW(hInternet: Pointer; lpszUrl: PWideChar;
  lpszHeaders: PWideChar; dwHeadersLength: DWORD; dwFlags: DWORD;
  dwContext: PtrUInt): Pointer; stdcall; external 'wininet.dll';
function InternetReadFile(hFile: Pointer; lpBuffer: Pointer;
  dwNumberOfBytesToRead: DWORD; var lpdwNumberOfBytesRead: DWORD): BOOL; stdcall;
  external 'wininet.dll';
function InternetCloseHandle(hInternet: Pointer): BOOL; stdcall;
  external 'wininet.dll';
function HttpQueryInfoW(hRequest: Pointer; dwInfoLevel: DWORD;
  lpBuffer: Pointer; var lpdwBufferLength: DWORD;
  lpdwIndex: PDWORD): BOOL; stdcall; external 'wininet.dll';

function GdiplusStartup(var token: PtrUInt; input: Pointer;
  output: Pointer): Integer; stdcall; external 'gdiplus.dll';
function GdipCreateBitmapFromFile(filename: PWideChar;
  var bitmap: Pointer): Integer; stdcall; external 'gdiplus.dll';
function GdipGetImageThumbnail(image: Pointer; thumbWidth, thumbHeight: DWORD;
  var thumb: Pointer; callback: Pointer; callbackData: Pointer): Integer; stdcall;
  external 'gdiplus.dll';
function GdipCreateHICONFromBitmap(bitmap: Pointer;
  var hbm: HICON): Integer; stdcall; external 'gdiplus.dll';
function GdipDisposeImage(image: Pointer): Integer; stdcall;
  external 'gdiplus.dll';

type
  TFaviconThread = class(TThread)
  private
    FKey, FScheme, FAuthority, FCacheDir: string;
  protected
    procedure Execute; override;
  public
    constructor Create(const AKey, AScheme, AAuthority, ACacheDir: string);
  end;

  TIconDict = specialize TDictionary<string, HICON>;

var
  CacheLock: TRTLCriticalSection;
  IconCache: TIconDict;
  PendingList, FailedList: TStringList;
  CacheDir: string;
  CacheVersion: Integer = 0;
  GpToken: PtrUInt;
  GpReady: Boolean = False;
  GpFailed: Boolean = False;

function EnsureGdiplus: Boolean;
var
  Input: TGdiplusStartupInput;
begin
  if GpReady then Exit(True);
  if GpFailed then Exit(False);
  try
    FillChar(Input, SizeOf(Input), 0);
    Input.GdiplusVersion := 1;
    if GdiplusStartup(GpToken, @Input, nil) = 0 then
      GpReady := True
    else
      GpFailed := True;
  except
    GpFailed := True;
  end;
  Result := GpReady;
end;

function LoadIconFile(const AFile, AExt: string): HICON;
var
  WFile: UnicodeString;
  Bmp, Thumb: Pointer;
  H: HICON;
begin
  Result := 0;
  WFile := UnicodeString(AFile);
  if AExt = '.ico' then
  begin
    Result := LoadImageW(0, PWideChar(WFile), IMAGE_ICON, 32, 32, LR_LOADFROMFILE);
    if Result <> 0 then Exit;
  end;
  if EnsureGdiplus then
  begin
    Bmp := nil;
    if GdipCreateBitmapFromFile(PWideChar(WFile), Bmp) = 0 then
    begin
      Thumb := nil;
      if GdipGetImageThumbnail(Bmp, 32, 32, Thumb, nil, nil) = 0 then
      begin
        H := 0;
        if GdipCreateHICONFromBitmap(Thumb, H) = 0 then
          Result := H;
        GdipDisposeImage(Thumb);
      end
      else
      begin
        H := 0;
        if GdipCreateHICONFromBitmap(Bmp, H) = 0 then
          Result := H;
      end;
      GdipDisposeImage(Bmp);
    end;
  end;
end;

function LoadCachedIcon(const AKey, ADir: string): HICON;
var
  F: string;
begin
  Result := 0;
  F := IncludeTrailingPathDelimiter(ADir) + AKey + '.ico';
  if FileExists(F) then
    Result := LoadIconFile(F, '.ico');
  if Result = 0 then
  begin
    F := IncludeTrailingPathDelimiter(ADir) + AKey + '.png';
    if FileExists(F) then
      Result := LoadIconFile(F, '.png');
  end;
end;

function HttpGet(const AUrl: string; AMaxBytes: Integer; out AData: TBytes): Boolean;
var
  WAgent, WUrl: UnicodeString;
  hInet, hUrl: Pointer;
  Timeout: DWORD;
  Flags: DWORD;
  Status, StatusLen: DWORD;
  Buf: array[0..8191] of Byte;
  Read, Total: Integer;
  NRead: DWORD;
begin
  Result := False;
  SetLength(AData, 0);
  if AUrl = '' then Exit;
  WAgent := UnicodeString(USER_AGENT);
  WUrl := UnicodeString(AUrl);
  hInet := InternetOpenW(PWideChar(WAgent), INTERNET_OPEN_TYPE_PRECONFIG,
    nil, nil, 0);
  if hInet = nil then Exit;
  try
    Timeout := 1800;
    InternetSetOptionW(hInet, INTERNET_OPTION_CONNECT_TIMEOUT, @Timeout, SizeOf(Timeout));
    Timeout := 3000;
    InternetSetOptionW(hInet, INTERNET_OPTION_SEND_TIMEOUT, @Timeout, SizeOf(Timeout));
    Timeout := 4000;
    InternetSetOptionW(hInet, INTERNET_OPTION_RECEIVE_TIMEOUT, @Timeout, SizeOf(Timeout));

    Flags := INTERNET_FLAG_RELOAD or INTERNET_FLAG_NO_CACHE_WRITE or INTERNET_FLAG_NO_UI;
    if Pos('https://', LowerCase(AUrl)) = 1 then
      Flags := Flags or INTERNET_FLAG_SECURE;

    hUrl := InternetOpenUrlW(hInet, PWideChar(WUrl), nil, 0, Flags, 0);
    if hUrl = nil then Exit;
    try
      Status := 0;
      StatusLen := SizeOf(Status);
      if HttpQueryInfoW(hUrl, HTTP_QUERY_STATUS_CODE or HTTP_QUERY_FLAG_NUMBER,
        @Status, StatusLen, nil) and ((Status < 200) or (Status >= 300)) then
        Exit;
      Total := 0;
      repeat
        if not InternetReadFile(hUrl, @Buf[0], SizeOf(Buf), NRead) then
          Exit;
        if NRead = 0 then Break;
        if Total + Integer(NRead) > AMaxBytes then
          Exit;
        SetLength(AData, Total + Integer(NRead));
        Move(Buf[0], AData[Total], NRead);
        Inc(Total, Integer(NRead));
      until False;
      Result := Total > 0;
    finally
      InternetCloseHandle(hUrl);
    end;
  finally
    InternetCloseHandle(hInet);
  end;
end;

function IsPng(const AData: TBytes): Boolean;
begin
  Result := (Length(AData) >= 8) and
    (AData[0] = $89) and (AData[1] = $50) and (AData[2] = $4E) and (AData[3] = $47) and
    (AData[4] = $0D) and (AData[5] = $0A) and (AData[6] = $1A) and (AData[7] = $0A);
end;

function IsIco(const AData: TBytes): Boolean;
begin
  Result := (Length(AData) >= 6) and
    (AData[0] = 0) and (AData[1] = 0) and (AData[2] = 1) and (AData[3] = 0);
end;

function SaveAndDecodeIcon(const AKey, ADir: string; const AData: TBytes): HICON;
var
  Ext, FileName: string;
  FS: TFileStream;
begin
  Result := 0;
  if IsPng(AData) then
    Ext := '.png'
  else if IsIco(AData) then
    Ext := '.ico'
  else
    Exit;
  if Length(AData) > 1024 * 1024 then Exit;
  try
    ForceDirectories(ADir);
    FileName := IncludeTrailingPathDelimiter(ADir) + AKey + Ext;
    FS := TFileStream.Create(FileName, fmCreate);
    try
      FS.WriteBuffer(AData[0], Length(AData));
    finally
      FS.Free;
    end;
    Result := LoadIconFile(FileName, Ext);
    if Result = 0 then
      DeleteFile(FileName);
  except
    Result := 0;
  end;
end;

function ExtractAttr(const ATag, AAttr: string): string;
var
  LTag, LA: string;
  P, I, Q: Integer;
begin
  Result := '';
  LTag := LowerCase(ATag);
  LA := LowerCase(AAttr) + '=';
  P := Pos(LA, LTag);
  if P = 0 then Exit;
  I := P + Length(LA);
  while (I <= Length(ATag)) and (ATag[I] in [' ', #9, #10, #13]) do Inc(I);
  if I > Length(ATag) then Exit;
  if ATag[I] in ['"', ''''] then
  begin
    Q := I + 1;
    while (Q <= Length(ATag)) and (ATag[Q] <> ATag[I]) do Inc(Q);
    Result := Copy(ATag, I + 1, Q - I - 1);
  end
  else
  begin
    Q := I;
    while (Q <= Length(ATag)) and not (ATag[Q] in [' ', #9, #10, #13, '>']) do Inc(Q);
    Result := Copy(ATag, I, Q - I);
  end;
end;

function ResolveHref(const AScheme, AAuthority, AHref: string): string;
var
  H: string;
begin
  H := Trim(AHref);
  H := StringReplace(H, '&amp;', '&', [rfReplaceAll, rfIgnoreCase]);
  Result := '';
  if H = '' then Exit;
  if (Pos('http://', LowerCase(H)) = 1) or (Pos('https://', LowerCase(H)) = 1) then
    Exit(H);
  if Copy(H, 1, 2) = '//' then
    Exit(AScheme + ':' + H);
  if H[1] = '/' then
    Exit(AScheme + '://' + AAuthority + H);
  Result := AScheme + '://' + AAuthority + '/' + H;
end;

function FindIconHref(const AHtml, AScheme, AAuthority: string): string;
var
  LowerHtml, Tag, LTag, Href, LHref: string;
  P, Q, Start: Integer;
begin
  Result := '';
  LowerHtml := LowerCase(AHtml);
  Start := 1;
  while True do
  begin
    P := PosEx('<link', LowerHtml, Start);
    if P = 0 then Break;
    Q := PosEx('>', LowerHtml, P);
    if Q = 0 then Break;
    Tag := Copy(AHtml, P, Q - P + 1);
    LTag := Copy(LowerHtml, P, Q - P + 1);
    Start := Q + 1;
    if (Pos('rel=', LTag) = 0) or (Pos('icon', LTag) = 0) then Continue;
    Href := ExtractAttr(Tag, 'href');
    if Href = '' then Continue;
    LHref := LowerCase(Href);
    if (Pos('data:', LHref) = 1) or (Pos('javascript:', LHref) = 1) then Continue;
    // GDI+ 不能解 SVG，跳过等其它格式
    if (Pos('.svg', LHref) > 0) or (Pos('image/svg', LTag) > 0) then Continue;
    Result := ResolveHref(AScheme, AAuthority, Href);
    if Result <> '' then Exit;
  end;
end;

function SplitUrl(const AUrl: string; out AScheme, AAuthority: string): Boolean;
var
  S, Rest: string;
  P: Integer;
begin
  Result := False;
  AScheme := 'https';
  AAuthority := '';
  S := Trim(AUrl);
  if S = '' then Exit;
  P := Pos('://', S);
  if P > 0 then
  begin
    AScheme := LowerCase(Copy(S, 1, P - 1));
    Rest := Copy(S, P + 3, MaxInt);
  end
  else
    Rest := S;
  P := Pos('/', Rest);
  if P > 0 then Rest := Copy(Rest, 1, P - 1);
  P := Pos('?', Rest);
  if P > 0 then Rest := Copy(Rest, 1, P - 1);
  P := Pos('#', Rest);
  if P > 0 then Rest := Copy(Rest, 1, P - 1);
  P := LastDelimiter('@', Rest);
  if P > 0 then Rest := Copy(Rest, P + 1, MaxInt);
  if Rest = '' then Exit;
  if (AScheme <> 'http') and (AScheme <> 'https') then Exit;
  AAuthority := Rest;
  Result := True;
end;

function SanitizeHost(const AAuthority: string): string;
var
  I: Integer;
begin
  Result := LowerCase(AAuthority);
  for I := 1 to Length(Result) do
    if Result[I] in ['\', '/', ':', '*', '?', '"', '<', '>', '|', '[', ']'] then
      Result[I] := '_';
end;

constructor TFaviconThread.Create(const AKey, AScheme, AAuthority, ACacheDir: string);
begin
  FKey := AKey;
  FScheme := AScheme;
  FAuthority := AAuthority;
  FCacheDir := ACacheDir;
  FreeOnTerminate := True;
  inherited Create(False);
end;

procedure TFaviconThread.Execute;
var
  Base: string;
  Data, HtmlData: TBytes;
  Html: string;
  Icon: HICON;
  Idx: Integer;
begin
  Icon := 0;
  Base := FScheme + '://' + FAuthority;
  try
    // 1) 先试最常见的站点根图标
    if HttpGet(Base + '/favicon.ico', 524288, Data) then
      Icon := SaveAndDecodeIcon(FKey, FCacheDir, Data);
    if (Icon = 0) and HttpGet(Base + '/apple-touch-icon.png', 524288, Data) then
      Icon := SaveAndDecodeIcon(FKey, FCacheDir, Data);

    // 2) 解析首页 <link rel="icon|apple-touch-icon" href="...">
    if (Icon = 0) and HttpGet(Base + '/', 1024 * 1024, HtmlData) then
    begin
      SetString(Html, PAnsiChar(@HtmlData[0]), Length(HtmlData));
      Html := FindIconHref(Html, FScheme, FAuthority);
      if Html <> '' then
        if HttpGet(Html, 524288, Data) then
          Icon := SaveAndDecodeIcon(FKey, FCacheDir, Data);
    end;

    // 3) 再试备用路径
    if (Icon = 0) and HttpGet(Base + '/favicon.png', 524288, Data) then
      Icon := SaveAndDecodeIcon(FKey, FCacheDir, Data);
  finally
    EnterCriticalSection(CacheLock);
    try
      if Icon <> 0 then
      begin
        if IconCache.ContainsKey(FKey) then
          DestroyIcon(Icon)
        else
        begin
          IconCache.Add(FKey, Icon);
          Inc(CacheVersion);
        end;
      end
      else if FailedList.IndexOf(FKey) < 0 then
        FailedList.Add(FKey);
      Idx := PendingList.IndexOf(FKey);
      if Idx >= 0 then PendingList.Delete(Idx);
    finally
      LeaveCriticalSection(CacheLock);
    end;
  end;
end;

function FaviconCacheVersion: Integer;
begin
  Result := CacheVersion;
end;

function GetUrlIcon(const AUrl: string): HICON;
var
  Scheme, Authority, Key: string;
  Idx: Integer;
  H: HICON;
begin
  Result := 0;
  if not SplitUrl(AUrl, Scheme, Authority) then Exit;
  Key := SanitizeHost(Authority);
  if Key = '' then Exit;
  EnsureGdiplus;

  EnterCriticalSection(CacheLock);
  try
    if IconCache.TryGetValue(Key, Result) and (Result <> 0) then Exit;
    if FailedList.IndexOf(Key) >= 0 then Exit;
    if PendingList.IndexOf(Key) >= 0 then Exit;
    PendingList.Add(Key);
  finally
    LeaveCriticalSection(CacheLock);
  end;

  if CacheDir = '' then
    CacheDir := IncludeTrailingPathDelimiter(ExtractFilePath(ConfigFilePath)) + 'favicons';
  H := LoadCachedIcon(Key, CacheDir);

  EnterCriticalSection(CacheLock);
  try
    Idx := PendingList.IndexOf(Key);
    if Idx >= 0 then PendingList.Delete(Idx);
    if H <> 0 then
    begin
      if IconCache.TryGetValue(Key, Result) then
      begin
        DestroyIcon(H);
        Exit;
      end;
      IconCache.Add(Key, H);
      Inc(CacheVersion);
      Result := H;
      Exit;
    end;
  finally
    LeaveCriticalSection(CacheLock);
  end;

  TFaviconThread.Create(Key, Scheme, Authority, CacheDir);
  Result := 0;
end;

initialization
  InitializeCriticalSection(CacheLock);
  IconCache := TIconDict.Create;
  PendingList := TStringList.Create;
  PendingList.CaseSensitive := False;
  FailedList := TStringList.Create;
  FailedList.CaseSensitive := False;

end.
