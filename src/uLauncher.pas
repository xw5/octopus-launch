unit uLauncher;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Windows, uConfig, uLang;

// 执行一个菜单项：url 打默认浏览器、dir 打 explorer、app 带参数/工作目录/提权启动
procedure LaunchItem(AItem: TMenuItem);
// 打开网址；ABrowserPath 为空走默认浏览器，否则用指定浏览器 exe
procedure LaunchUrlInBrowser(const AURL, ABrowserPath: string);
// 复制文本到 Windows 剪贴板
procedure CopyTextToClipboard(const S: string);

implementation

uses
  ShellApi;

// 注意：FPC objfpc 模式下 string=AnsiString(UTF-8)，直接 PWideChar(s) 强转
// 会把字节流重解释成 UTF-16 变乱码（ShellExecute 返回 2/FILE_NOT_FOUND）。
// 必须经 UnicodeString 显式转码。
procedure ShellOpen(const AVerb, AFile, AParams, AWorkDir: string);
var
  Verb: PWideChar;
  UVerb: UnicodeString;
begin
  if AVerb = '' then
    Verb := nil
  else
  begin
    UVerb := UnicodeString(AVerb);
    Verb := PWideChar(UVerb);
  end;
  ShellExecuteW(0, Verb,
    PWideChar(UnicodeString(AFile)),
    PWideChar(UnicodeString(AParams)),
    PWideChar(UnicodeString(AWorkDir)),
    SW_SHOWNORMAL);
end;

procedure LaunchUrlInBrowser(const AURL, ABrowserPath: string);
var
  Url, Browser, UrlArg: string;
  Ret: Integer;
begin
  Url := Trim(AURL);
  if Url = '' then Exit;
  if (Pos('://', Url) = 0) and (Pos('mailto:', LowerCase(Url)) <> 1) then
    Url := 'https://' + Url;

  Browser := Trim(ABrowserPath);
  if Browser = '' then
  begin
    Ret := ShellExecuteW(0, 'open', PWideChar(UnicodeString(Url)),
      nil, nil, SW_SHOWNORMAL);
    DebugLog(Format('LaunchItem url ret=%d target=%s', [Ret, Url]));
    if Ret <= 32 then
    begin
      // 兜底：交给 cmd start 调默认浏览器
      Ret := ShellExecuteW(0, 'open', 'cmd.exe',
        PWideChar(UnicodeString('/c start "" "' + Url + '"')),
        nil, SW_HIDE);
      DebugLog(Format('LaunchItem url fallback ret=%d', [Ret]));
    end;
    Exit;
  end;

  if not FileExists(Browser) then
  begin
    MessageBoxW(0, PWideChar(UnicodeString(L(lkBrowserNotExist) + Browser)),
      PWideChar(UnicodeString('octopus-launch')), MB_ICONWARNING);
    Exit;
  end;

  UrlArg := '"' + StringReplace(Url, '"', '%22', [rfReplaceAll]) + '"';
  Ret := ShellExecuteW(0, 'open', PWideChar(UnicodeString(Browser)),
    PWideChar(UnicodeString(UrlArg)), nil, SW_SHOWNORMAL);
  DebugLog(Format('LaunchUrlInBrowser ret=%d browser=%s url=%s',
    [Ret, Browser, Url]));
  if Ret <= 32 then
  begin
    Ret := ShellExecuteW(0, 'open', 'cmd.exe',
      PWideChar(UnicodeString('/c start "" "' + Browser + '" "' + Url + '"')),
      nil, SW_HIDE);
    DebugLog(Format('LaunchUrlInBrowser fallback ret=%d', [Ret]));
  end;
end;

procedure CopyTextToClipboard(const S: string);
var
  W: UnicodeString;
  N: NativeUInt;
  HMem: THandle;
  Data: Pointer;
begin
  if not OpenClipboard(0) then Exit;
  try
    EmptyClipboard;
    W := UnicodeString(S);
    N := (Length(W) + 1) * SizeOf(WideChar);
    HMem := GlobalAlloc(GMEM_MOVEABLE, N);
    if HMem = 0 then Exit;
    Data := GlobalLock(HMem);
    if Data = nil then
    begin
      GlobalFree(HMem);
      Exit;
    end;
    FillChar(Data^, N, 0);
    if Length(W) > 0 then
      Move(PWideChar(W)^, Data^, Length(W) * SizeOf(WideChar));
    GlobalUnlock(HMem);
    if SetClipboardData(CF_UNICODETEXT, HMem) = 0 then
      GlobalFree(HMem);
  finally
    CloseClipboard;
  end;
end;

procedure LaunchItem(AItem: TMenuItem);
var
  Target, WorkDir: string;
begin
  case AItem.Typ of
    itUrl:
      LaunchUrlInBrowser(AItem.Target, '');
    itDir:
      begin
        Target := Trim(AItem.Target);
        if not DirectoryExists(Target) then
        begin
          MessageBoxW(0, PWideChar(WideString(L(lkDirNotExist) + Target)),
            'octopus-launch', MB_ICONWARNING);
          Exit;
        end;
        ShellOpen('open', 'explorer.exe', '"' + Target + '"', '');
      end;
    itApp:
      begin
        Target := Trim(AItem.Target);
        if not FileExists(Target) then
        begin
          MessageBoxW(0, PWideChar(WideString(L(lkAppNotExist) + Target)),
            'octopus-launch', MB_ICONWARNING);
          Exit;
        end;
        WorkDir := Trim(AItem.WorkDir);
        if WorkDir = '' then
          WorkDir := ExtractFilePath(Target);
        if AItem.Admin then
          ShellOpen('runas', Target, AItem.Params, WorkDir)
        else
          ShellOpen('open', Target, AItem.Params, WorkDir);
      end;
  end;
end;

end.
