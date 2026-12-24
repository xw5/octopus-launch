unit uConfig;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Contnrs, fpjson, jsonparser, uLang;

type
  TItemType = (itApp, itUrl, itDir, itSep);

  TMenuItem = class;

  { TMenuItemList }
  TMenuItemList = class(TObjectList)
  private
    function GetItem(Index: Integer): TMenuItem;
  public
    function Add(AItem: TMenuItem): Integer;
    property Items[Index: Integer]: TMenuItem read GetItem; default;
  end;

  { TMenuItem }
  TMenuItem = class
  public
    Caption: string;
    Typ: TItemType;
    Target: string;
    Params: string;
    WorkDir: string;
    Admin: Boolean;
    Children: TMenuItemList;
    constructor Create; virtual;
    destructor Destroy; override;
  end;

  { TBrowserItem / TBrowserList - 可选浏览器列表 }
  TBrowserItem = class
  public
    Name: string;
    Path: string;
    constructor Create(const AName, APath: string);
  end;

  TBrowserList = class(TObjectList)
  private
    function GetItem(Index: Integer): TBrowserItem;
  public
    function AddBrowser(const AName, APath: string): Integer;
    function IndexByPath(const APath: string): Integer;
    property Items[Index: Integer]: TBrowserItem read GetItem; default;
  end;

  TEdge = (edTop, edBottom, edLeft, edRight);
  TEdges = set of TEdge;

  { TConfig }
  TConfig = class
  public
    Edges: TEdges;
    DwellMs: Integer;
    EdgeZonePx: Integer;   // 边缘触发热区宽度 px
    Language: string;      // 界面语言 'zh'/'en'/'system'（system=跟随系统，默认）
    Items: TMenuItemList;
    Browsers: TBrowserList;
    constructor Create;
    destructor Destroy; override;
    procedure LoadFromFile(const AFile: string);
    procedure SaveToFile(const AFile: string);
  end;

function ConfigFilePath: string;
// 自动探测本机已安装的浏览器并写入列表（去重）
procedure FillDetectedBrowsers(AList: TBrowserList);
function ItemTypeToStr(T: TItemType): string;
function StrToItemType(const S: string): TItemType;
procedure DebugLog(const S: string);  // 追加调试日志到 config 同目录 debug.log
// 菜单项列表与 JSON 文件互转（导出/导入整个菜单，不含触发等其他配置）
procedure SaveMenuToJSON(const AFile: string; Items: TMenuItemList);
procedure LoadMenuFromJSON(const AFile: string; Items: TMenuItemList);

var
  Config: TConfig;

implementation

uses
  Registry, Windows;

const
  APP_DIR_NAME = 'octopus-launch';

function ConfigFilePath: string;
var
  Dir: string;
begin
  Dir := IncludeTrailingPathDelimiter(GetAppConfigDir(False)) + APP_DIR_NAME;
  ForceDirectories(Dir);
  Result := IncludeTrailingPathDelimiter(Dir) + 'config.json';
end;

function ItemTypeToStr(T: TItemType): string;
begin
  case T of
    itApp: Result := 'app';
    itUrl: Result := 'url';
    itDir: Result := 'dir';
    itSep: Result := 'sep';
  else
    Result := 'app';
  end;
end;

function StrToItemType(const S: string): TItemType;
begin
  if S = 'url' then Result := itUrl
  else if S = 'dir' then Result := itDir
  else if S = 'sep' then Result := itSep
  else Result := itApp;
end;

procedure DebugLog(const S: string);
var
  F: TextFile;
begin
  AssignFile(F, ExtractFilePath(ConfigFilePath) + 'debug.log');
  if FileExists(ExtractFilePath(ConfigFilePath) + 'debug.log') then
    Append(F)
  else
    Rewrite(F);
  try
    Writeln(F, FormatDateTime('hh:nn:ss.zzz', Now) + ' ' + S);
  finally
    CloseFile(F);
  end;
end;

{ TBrowserItem / TBrowserList }

constructor TBrowserItem.Create(const AName, APath: string);
begin
  inherited Create;
  Name := AName;
  Path := APath;
end;

function TBrowserList.GetItem(Index: Integer): TBrowserItem;
begin
  Result := TBrowserItem(inherited Items[Index]);
end;

function TBrowserList.AddBrowser(const AName, APath: string): Integer;
begin
  Result := inherited Add(TBrowserItem.Create(AName, APath));
end;

function TBrowserList.IndexByPath(const APath: string): Integer;
var
  I: Integer;
begin
  for I := 0 to Count - 1 do
    if SameText(Items[I].Path, APath) then
      Exit(I);
  Result := -1;
end;

function WideToUtf8(P: PWideChar): string;
var
  N: Integer;
begin
  Result := '';
  if P = nil then Exit;
  N := WideCharToMultiByte(CP_UTF8, 0, P, -1, nil, 0, nil, nil);
  if N <= 1 then Exit;
  SetLength(Result, N - 1);
  WideCharToMultiByte(CP_UTF8, 0, P, -1, PAnsiChar(Result), N, nil, nil);
end;

function ExpandEnvStr(const S: string): string;
var
  Buf: array[0..2047] of WideChar;
  W: UnicodeString;
  N: DWORD;
begin
  if S = '' then Exit('');
  W := UnicodeString(S);
  N := ExpandEnvironmentStringsW(PWideChar(W), @Buf[0], Length(Buf));
  if (N > 0) and (N <= Length(Buf)) then
    Result := WideToUtf8(@Buf[0])
  else
    Result := S;
end;

function ExtractExePath(const ACmd: string): string;
var
  S, Low: string;
  P: Integer;
begin
  Result := '';
  S := Trim(ACmd);
  if S = '' then Exit;
  if S[1] = '"' then
  begin
    P := Pos('"', Copy(S, 2, MaxInt));
    if P > 0 then
      S := Copy(S, 2, P - 1)
    else
      S := Copy(S, 2, MaxInt);
  end
  else
  begin
    Low := LowerCase(S);
    P := Pos('.exe', Low);
    if P > 0 then
      S := Copy(S, 1, P + 3)
    else
    begin
      P := Pos(' ', S);
      if P > 0 then S := Copy(S, 1, P - 1);
    end;
  end;
  Result := Trim(S);
  if Result <> '' then
    Result := ExpandEnvStr(Result);
end;

function GuessBrowserName(const APath: string): string;
var
  L: string;
begin
  L := LowerCase(APath);
  if Pos('msedge', L) > 0 then
    Result := 'Microsoft Edge'
  else if Pos('360se', L) > 0 then
    Result := '360安全浏览器'
  else if Pos('360chrome', L) > 0 then
    Result := '360极速浏览器'
  else if Pos('qqbrowser', L) > 0 then
    Result := 'QQ浏览器'
  else if Pos('sogou', L) > 0 then
    Result := '搜狗浏览器'
  else if Pos('ucbrowser', L) > 0 then
    Result := 'UC浏览器'
  else if Pos('2345explorer', L) > 0 then
    Result := '2345浏览器'
  else if Pos('quark', L) > 0 then
    Result := '夸克浏览器'
  else if Pos('firefox', L) > 0 then
    Result := 'Mozilla Firefox'
  else if Pos('brave', L) > 0 then
    Result := 'Brave'
  else if Pos('vivaldi', L) > 0 then
    Result := 'Vivaldi'
  else if Pos('opera', L) > 0 then
    Result := 'Opera'
  else if Pos('chrome', L) > 0 then
    Result := 'Google Chrome'
  else if Pos('iexplore', L) > 0 then
    Result := 'Internet Explorer'
  else
    Result := ChangeFileExt(ExtractFileName(APath), '');
end;

procedure AddBrowserCandidate(AList: TBrowserList; const AName, APath: string);
var
  P, N: string;
  I: Integer;
begin
  P := Trim(APath);
  if (Length(P) >= 2) and (P[1] = '"') and (P[Length(P)] = '"') then
    P := Copy(P, 2, Length(P) - 2);
  P := ExpandEnvStr(P);
  if (P = '') or not FileExists(P) then Exit;
  if AList.IndexByPath(P) >= 0 then Exit;
  N := Trim(AName);
  if N = '' then N := GuessBrowserName(P);
  // 同一程序不同安装目录（如 64/32 位 IE）只保留首次发现的一项
  for I := 0 to AList.Count - 1 do
    if SameText(ExtractFileName(AList[I].Path), ExtractFileName(P)) and
       SameText(AList[I].Name, N) then
      Exit;
  AList.AddBrowser(N, P);
end;

function RegReadString(ARoot: HKEY; const ASubKey, AValue: string): string;
var
  R: TRegistry;
  W: UnicodeString;
begin
  Result := '';
  R := TRegistry.Create(KEY_READ);
  try
    R.RootKey := ARoot;
    if R.OpenKeyReadOnly(ASubKey) and R.ValueExists(AValue) then
    begin
      W := R.ReadString(UnicodeString(AValue));
      Result := WideToUtf8(PWideChar(W));
    end;
  finally
    R.Free;
  end;
end;

function EnvVar(const AName: string): string;
var
  Buf: array[0..1023] of WideChar;
  N: DWORD;
begin
  N := GetEnvironmentVariableW(PWideChar(UnicodeString(AName)), @Buf[0], Length(Buf));
  if N = 0 then
    Result := ''
  else
    Result := WideToUtf8(@Buf[0]);
end;

procedure FillDetectedBrowsers(AList: TBrowserList);
const
  APP_EXES: array[0..12] of string = (
    'msedge.exe', 'chrome.exe', 'firefox.exe', 'brave.exe', 'opera.exe',
    'vivaldi.exe', '360se.exe', '360chrome.exe', 'qqbrowser.exe',
    'sogouexplorer.exe', 'ucbrowser.exe', '2345explorer.exe', 'iexplore.exe'
  );
var
  R: TRegistry;
  ProgId, Cmd, Exe, Name, Sub, Base: string;
  Names: TStringList;
  I, J, G: Integer;
  Roots: array[0..1] of HKEY;
  Bases: array[0..1] of string;
  PF, PF86, LAD: string;

  procedure ScanStartMenuInternet;
  var
    K, M, LI: Integer;
  begin
    for K := 0 to High(Roots) do
      for M := 0 to High(Bases) do
      begin
        Base := Bases[M] + '\Clients\StartMenuInternet';
        if not R.OpenKeyReadOnly(Base) then Continue;
        Names.Clear;
        R.GetKeyNames(Names);
        for LI := 0 to Names.Count - 1 do
        begin
          Sub := Base + '\' + Names[LI];
          Name := RegReadString(Roots[K], Sub, '');
          if Name = '' then
            Name := RegReadString(Roots[K], Sub + '\Capabilities', 'ApplicationName');
          Cmd := RegReadString(Roots[K], Sub + '\shell\open\command', '');
          Exe := ExtractExePath(Cmd);
          AddBrowserCandidate(AList, Name, Exe);
        end;
      end;
  end;

begin
  if AList = nil then Exit;
  PF := EnvVar('ProgramFiles');
  PF86 := EnvVar('ProgramFiles(x86)');
  LAD := EnvVar('LOCALAPPDATA');
  Roots[0] := HKEY_LOCAL_MACHINE;
  Roots[1] := HKEY_CURRENT_USER;
  Bases[0] := 'SOFTWARE';
  Bases[1] := 'SOFTWARE\WOW6432Node';
  Names := TStringList.Create;
  R := TRegistry.Create(KEY_READ);
  try
    // 1) 默认浏览器（http 关联）
    ProgId := RegReadString(HKEY_CURRENT_USER,
      'Software\Microsoft\Windows\Shell\Associations\UrlAssociations\http\UserChoice',
      'ProgId');
    if ProgId <> '' then
    begin
      Cmd := RegReadString(HKEY_CLASSES_ROOT, ProgId + '\shell\open\command', '');
      Exe := ExtractExePath(Cmd);
      AddBrowserCandidate(AList, '', Exe);
    end;

    // 2) 开始菜单互联网客户端注册项（名称较准确）
    ScanStartMenuInternet;

    // 3) App Paths
    for J := 0 to High(Roots) do
      for I := 0 to High(Bases) do
      begin
        Base := Bases[I] + '\Microsoft\Windows\CurrentVersion\App Paths';
        for G := 0 to High(APP_EXES) do
        begin
          Cmd := RegReadString(Roots[J], Base + '\' + APP_EXES[G], '');
          Exe := ExtractExePath(Cmd);
          AddBrowserCandidate(AList, '', Exe);
        end;
      end;
  finally
    R.Free;
    Names.Free;
  end;

  // 4) 常见安装路径兜底
  AddBrowserCandidate(AList, 'Microsoft Edge', PF86 + '\Microsoft\Edge\Application\msedge.exe');
  AddBrowserCandidate(AList, 'Microsoft Edge', PF + '\Microsoft\Edge\Application\msedge.exe');
  AddBrowserCandidate(AList, 'Google Chrome', PF + '\Google\Chrome\Application\chrome.exe');
  AddBrowserCandidate(AList, 'Google Chrome', PF86 + '\Google\Chrome\Application\chrome.exe');
  AddBrowserCandidate(AList, 'Google Chrome', LAD + '\Google\Chrome\Application\chrome.exe');
  AddBrowserCandidate(AList, 'Mozilla Firefox', PF + '\Mozilla Firefox\firefox.exe');
  AddBrowserCandidate(AList, 'Mozilla Firefox', PF86 + '\Mozilla Firefox\firefox.exe');
  AddBrowserCandidate(AList, 'Brave', PF + '\BraveSoftware\Brave-Browser\Application\brave.exe');
  AddBrowserCandidate(AList, 'Brave', PF86 + '\BraveSoftware\Brave-Browser\Application\brave.exe');
  AddBrowserCandidate(AList, 'Opera', LAD + '\Programs\Opera\opera.exe');
  AddBrowserCandidate(AList, 'Opera', PF + '\Opera\opera.exe');
  AddBrowserCandidate(AList, 'Opera', PF + '\Opera\launcher.exe');
  AddBrowserCandidate(AList, 'Vivaldi', LAD + '\Vivaldi\Application\vivaldi.exe');
  AddBrowserCandidate(AList, 'Vivaldi', PF + '\Vivaldi\Application\vivaldi.exe');
  AddBrowserCandidate(AList, '360安全浏览器', PF86 + '\360\360se6\Application\360se.exe');
  AddBrowserCandidate(AList, '360安全浏览器', PF + '\360\360se6\Application\360se.exe');
  AddBrowserCandidate(AList, '360极速浏览器', PF86 + '\360\360chrome\chrome\360chrome.exe');
  AddBrowserCandidate(AList, '360极速浏览器', LAD + '\360Chrome\Chrome\Application\360chrome.exe');
  AddBrowserCandidate(AList, 'QQ浏览器', PF + '\Tencent\QQBrowser\QQBrowser.exe');
  AddBrowserCandidate(AList, 'QQ浏览器', PF86 + '\Tencent\QQBrowser\QQBrowser.exe');
  AddBrowserCandidate(AList, '搜狗浏览器', PF86 + '\SogouExplorer\SogouExplorer.exe');
  AddBrowserCandidate(AList, '搜狗浏览器', PF + '\SogouExplorer\SogouExplorer.exe');
  AddBrowserCandidate(AList, 'Internet Explorer', PF86 + '\Internet Explorer\iexplore.exe');
end;

{ TMenuItemList }

function TMenuItemList.GetItem(Index: Integer): TMenuItem;
begin
  Result := TMenuItem(inherited Items[Index]);
end;

function TMenuItemList.Add(AItem: TMenuItem): Integer;
begin
  Result := inherited Add(AItem);
end;

{ TMenuItem }

constructor TMenuItem.Create;
begin
  inherited Create;
  Children := TMenuItemList.Create(True);
end;

destructor TMenuItem.Destroy;
begin
  Children.Free;
  inherited Destroy;
end;

{ TConfig }

constructor TConfig.Create;
begin
  inherited Create;
  Items := TMenuItemList.Create(True);
  Browsers := TBrowserList.Create(True);
  Edges := [edTop, edBottom];
  DwellMs := 300;
  EdgeZonePx := 10;
  Language := 'system';  // 默认跟随系统
  SetLanguage(Language);
end;

destructor TConfig.Destroy;
begin
  Items.Free;
  Browsers.Free;
  inherited Destroy;
end;

procedure ParseMenuItem(AObj: TJSONObject; AItem: TMenuItem);
var
  J: TJSONData;
  Arr: TJSONArray;
  I: Integer;
  Child: TMenuItem;
begin
  AItem.Caption := AObj.Get('name', '');
  AItem.Typ := StrToItemType(AObj.Get('type', 'app'));
  AItem.Target := AObj.Get('target', '');
  AItem.Params := AObj.Get('params', '');
  AItem.WorkDir := AObj.Get('workdir', '');
  AItem.Admin := AObj.Get('admin', False);
  J := AObj.Find('children');
  if (J <> nil) and (J.JSONType = jtArray) then
  begin
    Arr := TJSONArray(J);
    for I := 0 to Arr.Count - 1 do
      if Arr.Objects[I] <> nil then
      begin
        Child := TMenuItem.Create;
        ParseMenuItem(Arr.Objects[I], Child);
        if (Child.Typ <> itSep) and (Child.Caption = '') then
          Child.Caption := L(lkUntitled);
        AItem.Children.Add(Child);
      end;
  end;
end;

{ 将 JSON 菜单数组解析进 Items（调用方负责先 Clear） }
procedure JSONToMenu(Arr: TJSONArray; Items: TMenuItemList);
var
  I: Integer;
  Item: TMenuItem;
begin
  for I := 0 to Arr.Count - 1 do
    if Arr.Objects[I] <> nil then
    begin
      Item := TMenuItem.Create;
      ParseMenuItem(Arr.Objects[I], Item);
      if (Item.Typ <> itSep) and (Item.Caption = '') then
        Item.Caption := L(lkUntitled);
      Items.Add(Item);
    end;
end;

procedure TConfig.LoadFromFile(const AFile: string);
var
  Root: TJSONData;
  Obj: TJSONObject;
  Arr: TJSONArray;
  J: TJSONData;
  I: Integer;
  EdgeStr: string;
  EdgeArr: TJSONArray;
begin
  if not FileExists(AFile) then
  begin
    FillDetectedBrowsers(Browsers);
    Exit;
  end;
  with TStringList.Create do
  try
    LoadFromFile(AFile, TEncoding.UTF8);
    Root := GetJSON(Text);
  finally
    Free;
  end;
  try
    if not (Root.JSONType = jtObject) then Exit;
    Obj := TJSONObject(Root);

    Edges := [];
    EdgeArr := TJSONArray(Obj.Find('edges'));
    if EdgeArr <> nil then
      for I := 0 to EdgeArr.Count - 1 do
      begin
        EdgeStr := EdgeArr.Strings[I];
        if EdgeStr = 'top' then Include(Edges, edTop)
        else if EdgeStr = 'bottom' then Include(Edges, edBottom)
        else if EdgeStr = 'left' then Include(Edges, edLeft)
        else if EdgeStr = 'right' then Include(Edges, edRight);
      end;

    DwellMs := Obj.Get('dwellMs', 300);
    if DwellMs < 0 then DwellMs := 0;
    if DwellMs > 5000 then DwellMs := 5000;

    EdgeZonePx := Obj.Get('edgeZone', 10);
    if EdgeZonePx < 2 then EdgeZonePx := 2;
    if EdgeZonePx > 200 then EdgeZonePx := 200;

    Language := Obj.Get('language', Language);
    SetLanguage(Language);

    Browsers.Clear;
    J := Obj.Find('browsers');
    if (J <> nil) and (J.JSONType = jtArray) then
    begin
      Arr := TJSONArray(J);
      for I := 0 to Arr.Count - 1 do
        if Arr.Objects[I] <> nil then
          Browsers.AddBrowser(Arr.Objects[I].Get('name', ''),
            Arr.Objects[I].Get('path', ''));
    end
    else
      FillDetectedBrowsers(Browsers);

    Items.Clear;
    Arr := TJSONArray(Obj.Find('menu'));
    if Arr <> nil then
      JSONToMenu(Arr, Items);
  finally
    Root.Free;
  end;
end;

procedure WriteItemToJSON(AItem: TMenuItem; AObj: TJSONObject);
var
  Arr: TJSONArray;
  I: Integer;
  ChildObj: TJSONObject;
begin
  AObj.Add('name', AItem.Caption);
  AObj.Add('type', ItemTypeToStr(AItem.Typ));
  AObj.Add('target', AItem.Target);
  AObj.Add('params', AItem.Params);
  AObj.Add('workdir', AItem.WorkDir);
  AObj.Add('admin', AItem.Admin);
  if AItem.Children.Count > 0 then
  begin
    Arr := TJSONArray.Create;
    for I := 0 to AItem.Children.Count - 1 do
    begin
      ChildObj := TJSONObject.Create;
      WriteItemToJSON(AItem.Children[I], ChildObj);
      Arr.Add(ChildObj);
    end;
    AObj.Add('children', Arr);
  end;
end;

{ 将 Items 序列化为 JSON 菜单数组（调用方负责释放返回值） }
function MenuToJSON(Items: TMenuItemList): TJSONArray;
var
  I: Integer;
  Obj: TJSONObject;
begin
  Result := TJSONArray.Create;
  for I := 0 to Items.Count - 1 do
  begin
    Obj := TJSONObject.Create;
    WriteItemToJSON(Items[I], Obj);
    Result.Add(Obj);
  end;
end;

procedure TConfig.SaveToFile(const AFile: string);
var
  Root: TJSONObject;
  EdgeArr, BrowserArr: TJSONArray;
  BrowserObj: TJSONObject;
  I: Integer;
begin
  Root := TJSONObject.Create;
  try
    EdgeArr := TJSONArray.Create;
    if edTop in Edges then EdgeArr.Add('top');
    if edBottom in Edges then EdgeArr.Add('bottom');
    if edLeft in Edges then EdgeArr.Add('left');
    if edRight in Edges then EdgeArr.Add('right');
    Root.Add('edges', EdgeArr);
    Root.Add('dwellMs', DwellMs);
    Root.Add('edgeZone', EdgeZonePx);
    Root.Add('language', Language);
    BrowserArr := TJSONArray.Create;
    for I := 0 to Browsers.Count - 1 do
    begin
      BrowserObj := TJSONObject.Create;
      BrowserObj.Add('name', Browsers[I].Name);
      BrowserObj.Add('path', Browsers[I].Path);
      BrowserArr.Add(BrowserObj);
    end;
    Root.Add('browsers', BrowserArr);
    Root.Add('menu', MenuToJSON(Items));

    ForceDirectories(ExtractFilePath(AFile));
    with TStringList.Create do
    try
      Text := Root.FormatJSON([], 2);
      SaveToFile(AFile, TEncoding.UTF8);
    finally
      Free;
    end;
  finally
    Root.Free;
  end;
end;

procedure SaveMenuToJSON(const AFile: string; Items: TMenuItemList);
var
  Arr: TJSONArray;
begin
  Arr := MenuToJSON(Items);
  try
    ForceDirectories(ExtractFilePath(AFile));
    with TStringList.Create do
    try
      Text := Arr.FormatJSON([], 2);
      SaveToFile(AFile, TEncoding.UTF8);
    finally
      Free;
    end;
  finally
    Arr.Free;
  end;
end;

procedure LoadMenuFromJSON(const AFile: string; Items: TMenuItemList);
var
  Root: TJSONData;
  J: TJSONData;
  Arr: TJSONArray;
begin
  if not FileExists(AFile) then Exit;
  with TStringList.Create do
  try
    LoadFromFile(AFile, TEncoding.UTF8);
    Root := GetJSON(Text);
  finally
    Free;
  end;
  try
    // 兼容两种格式：纯菜单数组，或完整配置对象里的 menu 字段
    if Root.JSONType = jtArray then
      Arr := TJSONArray(Root)
    else if Root.JSONType = jtObject then
    begin
      J := TJSONObject(Root).Find('menu');
      if (J <> nil) and (J.JSONType = jtArray) then
        Arr := TJSONArray(J)
      else
        Exit;
    end
    else
      Exit;
    Items.Clear;
    JSONToMenu(Arr, Items);
  finally
    Root.Free;
  end;
end;

initialization
  Config := TConfig.Create;

finalization
  Config.Free;

end.
