unit ReachUpdate;

{ Keeps Reach Out up to date by itself, without asking.

  A few minutes after start and then every few hours, Reach Out reads the
  update file (https://arnoldit.nl/downloads/reach/update.txt, or [Update]
  Url= in Reach.ini) in the background. When it names a newer build and is
  signed by the vendor's relay (ReachUpdateFile), the new Reach.exe is
  downloaded to the temp folder and checked: its size and SHA-256 must be
  exactly what the signed file says. Anything else is thrown away.

  The main window installs it once nothing is going on (no session, no open
  dialog, not in front of the person): the running Reach.exe is renamed to
  Reach.old.exe (Windows allows that), the new one takes its place, with the
  server and company name of a customer's own Reach Out built in again
  (ReachEmbed), and the new Reach Out is started; this one quits. Settings,
  the kept ID and the license live in %APPDATA%\Reach, so they stay.

  Installing by itself is part of Pro and Corporate (InstallAllowed, set from
  the license): with the free license a newer build is only reported, and the
  person downloads it from arnoldit.nl/software.

  A Reach Out that runs from the Delphi project's own Win32 / Win64 folders
  never updates itself, nor one with [Update] Enabled=0 or without a build
  number. When the program folder cannot be written (installed for all users
  in Program Files and not running as administrator), the Reach Support Agent
  service puts the new build in place (ReachServiceUpdate) and this Reach Out
  restarts on it; without that service it waits for a start that can. }

interface

uses
  Winapi.Windows, System.SysUtils, System.Classes, System.IOUtils;

type
  TUpdateLog = reference to procedure(const AText: string);

  /// What Install now did: the new build runs next (quit now), the support
  /// service puts it in place (it restarts by itself), or it failed (LastError)
  TInstallNow = (inRestart, inService, inFailed);

  IUpdaterAlive = interface
    function IsAlive: Boolean;
    procedure Kill;
  end;

  TUpdater = class
  private
    FUrl: string;
    FOwnBuild: Integer;
    FEnabled: Boolean;
    FBusy: Boolean;          // a check or download is running
    FNextCheck: UInt64;
    FReadyFile: string;      // the checked new Reach.exe in the temp folder
    FReadyBuild: Integer;
    FGaveUp: Boolean;        // the folder cannot be written: stop trying this run
    FHanded: Boolean;        // the support service was asked to install it
    FHandedAt: UInt64;
    FInstallAllowed: Boolean;  // a paid license: install by itself (else only tell)
    FAvailableBuild: Integer;  // a newer build seen, not installed (free license)
    FOffWhy: string;         // why automatic updates are off for this copy
    FLastCheck: TDateTime;   // when the last check finished (0 = not yet)
    FLastResult: string;     // what it found, in words
    FAlive: IUpdaterAlive;   // tells the background work this object still exists
    FLog: TUpdateLog;
    FLastError: string;      // why the last install attempt failed, in words
    procedure Log(const AText: string);
    procedure Fail(const AText: string);
    procedure StartCheck;
    function StartNewCopy(const AExe, ADir, AParams: string): Boolean;
  public
    constructor Create(const AUrl: string; AEnabled: Boolean; const ALog: TUpdateLog);
    destructor Destroy; override;
    /// Call about once a second from the main thread.
    procedure Tick;
    /// Checks right away (Settings > Updates > Check now), unless a check is
    /// already running. Also works when the automatic checks are off.
    procedure CheckNow;
    /// The state in words, for Settings > Updates.
    function StatusText: string;
    property Busy: Boolean read FBusy;
    /// A checked newer Reach.exe is waiting to be put in place.
    function Ready: Boolean;
    /// Puts it in place and starts it with AParams; True when this Reach Out
    /// must quit now. False (and logged) when it could not.
    function Install(const AParams: string): Boolean;
    /// "Install now" in a folder this copy cannot write (Program Files): the
    /// checked new Reach.exe is started as administrator (one Windows prompt)
    /// to put itself in place, then the new Reach Out is started. True when
    /// this Reach Out must quit now. Does not wait for the support service.
    function InstallElevated(const AParams: string): Boolean;
    /// Settings > Updates > Install now. In Program Files the support service
    /// is asked first (no Windows prompt, which nobody may be there to answer
    /// in a help session); the administrator prompt only without the service
    /// or when the service did not manage. Also tries again after an earlier
    /// attempt gave up. On inFailed, LastError says why.
    function InstallNow(const AParams: string): TInstallNow;
    /// Why the last install attempt failed ('' = it did not).
    property LastError: string read FLastError;
    property OwnBuild: Integer read FOwnBuild;
    property ReadyBuild: Integer read FReadyBuild;
    /// Automatic installing is part of Pro and Corporate: the main window sets
    /// this from the license. Without it a newer build is only reported.
    property InstallAllowed: Boolean read FInstallAllowed write FInstallAllowed;
    /// A newer build that is out but not installed here (0 = none known).
    property AvailableBuild: Integer read FAvailableBuild;
    /// Installed in Program Files: the support service (ReachServiceUpdate)
    /// was asked to put the new build in place; Install restarts once it is.
    property HandedToService: Boolean read FHanded;
  end;

const
  DefaultUpdateUrl = 'https://arnoldit.nl/downloads/reach/update.txt';

/// The update address to use: AConfigured (Reach.ini) when set, else the one
/// built into a customer's own Reach Out (Corporate: its own relay, which
/// keeps a copy of the vendor's updates), else DefaultUpdateUrl.
function EffectiveUpdateUrl(const AConfigured: string): string;

/// Where to download the Reach.exe a signed update file names. From a relay's
/// copy (an address ending in /reach/update.txt that is not the vendor's web
/// site) it is the Reach.exe next to it there; otherwise AInfoUrl. Either way
/// size and SHA-256 must match the signed file.
function UpdateExeUrl(const AUpdateUrl, AInfoUrl: string): string;

/// http:// or https://: the update file is signed and the download checked,
/// so a relay inside a company network may serve it over plain http.
function UpdateUrlAllowed(const AUrl: string): Boolean;

/// Where this Reach.exe was started from. Not ParamStr(0): once an update has
/// renamed the running file to Reach.old.exe, Windows reports that name.
function ReachExePath: string;

/// The build number in the version information of the Reach.exe at
/// ReachExePath (0 when none). After an update put a new file there, this is
/// the new build, not the one running.
function OwnBuildNumber: Integer;

/// Removes Reach.old*.exe left by an earlier update (at start).
procedure RemoveOldExe;

/// Reach.exe /applyupdate "<target Reach.exe>": run (as administrator) from
/// the checked download by InstallElevated; puts this exe in the target's
/// place, keeping a customer's built-in server and brand. True when the
/// command line asked for it (ExitCode 0 = done, 1 = failed): Reach.dpr quits.
function HandleApplyUpdate: Boolean;

implementation

uses
  Winapi.ShellAPI, System.Net.HttpClient, System.Hash, ReachUpdateFile, ReachEmbed,
  ReachServiceHost, ReachServiceUpdate;

const
  ServiceWaitMs = 10 * 60 * 1000;     // how long the service may take to install
  FirstCheckMs = 2 * 60 * 1000;       // a little after start
  CheckEveryMs = 3 * 60 * 60 * 1000;  // then every 3 hours
  RetryMs = 30 * 60 * 1000;           // after a failed check or download
  MaxExeSize = 64 * 1024 * 1024;
  // Install now after the service was asked: give it this long before the
  // administrator prompt is used instead
  ServiceTryMs = 2 * 60 * 1000;

/// A Windows error in words, with its number
function WinError(ACode: DWORD): string;
begin
  Result := Format('%s (Windows error %d)', [Trim(SysErrorMessage(ACode)), ACode]);
end;

type
  TUpdaterAlive = class(TInterfacedObject, IUpdaterAlive)
  private
    FAlive: Boolean;
  public
    constructor Create;
    function IsAlive: Boolean;
    procedure Kill;
  end;

constructor TUpdaterAlive.Create;
begin
  inherited Create;
  FAlive := True;
end;

function TUpdaterAlive.IsAlive: Boolean;
begin
  Result := FAlive;
end;

procedure TUpdaterAlive.Kill;
begin
  FAlive := False;
end;

var
  GExePath: string;  // ParamStr(0) at start (initialization below)

function ReachExePath: string;
begin
  Result := GExePath;
end;

function EffectiveUpdateUrl(const AConfigured: string): string;
begin
  Result := Trim(AConfigured);
  if Result = '' then
    try
      Result := Trim(EmbeddedConfig.ReadString('Update', 'Url', ''));
    except
      Result := '';
    end;
  if Result = '' then
    Result := DefaultUpdateUrl;
end;

function UpdateExeUrl(const AUpdateUrl, AInfoUrl: string): string;
const
  MirrorFile = '/reach/update.txt';
begin
  if SameText(AUpdateUrl, DefaultUpdateUrl) or
     not AUpdateUrl.EndsWith(MirrorFile, True) then
    Result := AInfoUrl
  else
    Result := Copy(AUpdateUrl, 1, Length(AUpdateUrl) - Length('update.txt')) + 'Reach.exe';
end;

function UpdateUrlAllowed(const AUrl: string): Boolean;
begin
  Result := AUrl.StartsWith('https://', True) or AUrl.StartsWith('http://', True);
end;

function OwnBuildNumber: Integer;
var
  Size, Dummy, Len: DWORD;
  Buf: TBytes;
  Info: PVSFixedFileInfo;
begin
  Result := 0;
  Size := GetFileVersionInfoSize(PChar(GExePath), Dummy);
  if Size = 0 then
    Exit;
  SetLength(Buf, Size);
  if GetFileVersionInfo(PChar(GExePath), 0, Size, @Buf[0]) and
     VerQueryValue(@Buf[0], '\', Pointer(Info), Len) and (Len > 0) then
    Result := LongRec(Info.dwFileVersionLS).Lo;
end;

function ExeDir: string;
begin
  Result := IncludeTrailingPathDelimiter(ExtractFilePath(GExePath));
end;

/// Running from the Delphi project's output folder (Win32\Debug etc.)?
function IsDevelopmentCopy: Boolean;
begin
  Result := FileExists(ExeDir + '..\..\Reach.dproj') or
    FileExists(ExeDir + '..\Reach.dproj');
end;

procedure RemoveOldExe;
var
  F: string;
begin
  try
    for F in TDirectory.GetFiles(ExeDir, 'Reach.old*.exe') do
      try
        TFile.Delete(F);
      except
        // still in use by another Reach Out (another user, the agent): later
      end;
  except
    // no listing: nothing to clean
  end;
end;

{ TUpdater }

constructor TUpdater.Create(const AUrl: string; AEnabled: Boolean;
  const ALog: TUpdateLog);
begin
  inherited Create;
  FUrl := EffectiveUpdateUrl(AUrl);
  FLog := ALog;
  FOwnBuild := OwnBuildNumber;
  FEnabled := AEnabled and (FOwnBuild > 0) and not IsDevelopmentCopy and
    UpdateUrlAllowed(FUrl);
  FAlive := TUpdaterAlive.Create;
  FNextCheck := TThread.GetTickCount64 + FirstCheckMs;
  if not AEnabled then
    FOffWhy := 'turned off in Reach.ini ([Update] Enabled=0)'
  else if FOwnBuild <= 0 then
    FOffWhy := 'this Reach.exe has no build number'
  else if IsDevelopmentCopy then
    FOffWhy := 'this copy runs from the Delphi project folder (a development copy)'
  else if not UpdateUrlAllowed(FUrl) then
    FOffWhy := 'the update address is not http:// or https://';
  if FEnabled and not SameText(FUrl, DefaultUpdateUrl) then
    Log('Updates come from ' + FUrl);
  if not FEnabled then
    Log(Format('Automatic updates off for this copy (build %d): %s', [FOwnBuild, FOffWhy]));
end;

procedure TUpdater.CheckNow;
begin
  if FBusy then
    Exit;
  // A checked download waiting already: nothing new to fetch
  if FReadyFile <> '' then
    Exit;
  FNextCheck := TThread.GetTickCount64 + CheckEveryMs;
  StartCheck;
end;

function TUpdater.StatusText: string;
var
  L: TStringList;
  Mins: Int64;
begin
  L := TStringList.Create;
  try
    L.Add(Format('This is Reach Out build %d.', [FOwnBuild]));
    if FBusy then
      L.Add('Checking for a new version now...')
    else if Ready then
      L.Add(Format('Build %d is downloaded and checked. It installs by itself as soon ' +
        'as Reach Out is not in use, or click Install now.', [FReadyBuild]))
    else if FAvailableBuild > 0 then
      L.Add(Format('Build %d is available. Installing updates by themselves is part of ' +
        'Pro and Corporate; with this license, download it at arnoldit.nl/software.',
        [FAvailableBuild]));
    if FLastCheck > 0 then
      L.Add('Last check: ' + FormatDateTime('yyyy-mm-dd hh:nn', FLastCheck) + ' - ' +
        FLastResult)
    else if not FBusy then
      L.Add('Not checked yet since Reach Out started.');
    if not FEnabled then
      L.Add('Automatic updates are off for this copy: ' + FOffWhy + '. Check now still ' +
        'shows whether there is a newer version.')
    else if FInstallAllowed then
    begin
      Mins := (Int64(FNextCheck) - Int64(TThread.GetTickCount64)) div 60000;
      if not FBusy and not Ready and (Mins >= 0) then
        L.Add(Format('Automatic updates are on (Pro / Corporate). Next check in about %d ' +
          'minute(s).', [Mins + 1]))
      else
        L.Add('Automatic updates are on (Pro / Corporate).');
    end
    else
      L.Add('With the free license Reach Out tells you about a new version; Pro and ' +
        'Corporate install it by themselves.');
    Result := L.Text;
  finally
    L.Free;
  end;
end;

destructor TUpdater.Destroy;
begin
  FAlive.Kill;  // late background results are dropped
  FAlive := nil;
  inherited;
end;

procedure TUpdater.Log(const AText: string);
begin
  if Assigned(FLog) then
    FLog('Update: ' + AText);
end;

procedure TUpdater.Fail(const AText: string);
begin
  FLastError := AText;
  Log(AText);
end;

function TUpdater.Ready: Boolean;
begin
  Result := FEnabled and not FGaveUp and (FReadyFile <> '') and FileExists(FReadyFile);
end;

procedure TUpdater.Tick;
begin
  if not FEnabled or FBusy or FGaveUp or (FReadyFile <> '') then
    Exit;
  if TThread.GetTickCount64 < FNextCheck then
    Exit;
  FNextCheck := TThread.GetTickCount64 + CheckEveryMs;
  StartCheck;
end;

procedure TUpdater.StartCheck;
var
  Alive: IUpdaterAlive;
  Url: string;
  Own: Integer;
  MayInstall: Boolean;
begin
  FBusy := True;
  Alive := FAlive;
  Url := FUrl;
  Own := FOwnBuild;
  MayInstall := FInstallAllowed and FEnabled;  // a development copy only looks
  TThread.CreateAnonymousThread(
    procedure
    var
      Http: THTTPClient;
      Resp: IHTTPResponse;
      Text, Why, Dest, Sha: string;
      Info: TUpdateInfo;
      Stream: TFileStream;
      Ok: Boolean;
      Msg: string;
    begin
      Ok := False;
      Msg := '';
      Dest := '';
      Info := Default(TUpdateInfo);
      Http := THTTPClient.Create;
      try
        try
          Http.ConnectionTimeout := 15000;
          Http.ResponseTimeout := 60000;
          Http.UserAgent := 'ReachOut/' + IntToStr(Own);
          Resp := Http.Get(Url + '?b=' + IntToStr(Own));  // past any cache
          if Resp.StatusCode <> 200 then
            Msg := Format('no update file (%d)', [Resp.StatusCode])
          else
          begin
            Text := Resp.ContentAsString(TEncoding.UTF8);
            if not ParseUpdateFile(Text, Info, Why) then
              Msg := 'update file refused: ' + Why
            else if Info.Build <= Own then
              Msg := ''  // up to date
            else if Info.Size > MaxExeSize then
              Msg := 'update refused: too large'
            else if not MayInstall then
              Msg := ''  // free license: only told (Queue below), not installed
            else
            begin
              Dest := TPath.Combine(TPath.GetTempPath, 'ReachUpdate');
              ForceDirectories(Dest);
              Dest := TPath.Combine(Dest, Format('Reach-%d.exe', [Info.Build]));
              Stream := TFileStream.Create(Dest, fmCreate);
              try
                // From the vendor's web site, or the copy on the company's own
                // relay (Corporate); checked against the signed file either way
                Resp := Http.Get(UpdateExeUrl(Url, Info.Url), Stream);
              finally
                Stream.Free;
              end;
              if Resp.StatusCode <> 200 then
                Msg := Format('download failed (%d)', [Resp.StatusCode])
              else if TFile.GetSize(Dest) <> Info.Size then
                Msg := 'download refused: wrong size'
              else
              begin
                Sha := LowerCase(THashSHA2.GetHashStringFromFile(Dest));
                if Sha <> Info.Sha256 then
                  Msg := 'download refused: it is not the signed Reach.exe'
                else
                  Ok := True;
              end;
              if not Ok then
                try
                  TFile.Delete(Dest);
                except
                end;
            end;
          end;
        except
          on E: Exception do
            Msg := 'check failed: ' + E.Message;
        end;
      finally
        Http.Free;
      end;
      TThread.Queue(nil,
        procedure
        begin
          if not Alive.IsAlive then
            Exit;
          FBusy := False;
          // For Settings > Updates
          FLastCheck := Now;
          if Ok then
            FLastResult := Format('build %d found and downloaded', [Info.Build])
          else if Msg <> '' then
            FLastResult := Msg
          else if Info.Build > Own then
            FLastResult := Format('build %d is available', [Info.Build])
          else
            FLastResult := 'Reach Out is up to date';
          if Ok then
          begin
            FReadyFile := Dest;
            FReadyBuild := Info.Build;
            Log(Format('build %d downloaded and checked; installs when Reach Out ' +
              'is not in use', [Info.Build]));
          end
          else if Msg <> '' then
          begin
            FNextCheck := TThread.GetTickCount64 + RetryMs;
            Log(Msg);
          end
          else if not MayInstall and (Info.Build > Own) and
            (Info.Build <> FAvailableBuild) then
          begin
            // Free license: automatic installing is part of Pro / Corporate
            FAvailableBuild := Info.Build;
            Log(Format('build %d is available; installing it by itself needs Pro or ' +
              'Corporate', [Info.Build]));
          end;
        end);
    end).Start;
end;

function CanWriteHere(const ADir: string): Boolean;
var
  Test: string;
  F: TFileStream;
begin
  Test := ADir + 'ReachUpdate.tmp';
  try
    F := TFileStream.Create(Test, fmCreate);
    F.Free;
    DeleteFile(Test);
    Result := True;
  except
    Result := False;
  end;
end;

function TUpdater.Install(const AParams: string): Boolean;
var
  Exe, Dir, NewExe, OldExe, Config: string;
  Code: DWORD;
begin
  Result := False;
  if not Ready then
    Exit;
  Exe := GExePath;
  Dir := ExeDir;
  if FHanded or not CanWriteHere(Dir) then
  begin
    // Program Files: the support service (LocalSystem) can write there. It
    // fetches and checks the signed build itself; this copy only asks, then
    // restarts once the new Reach.exe is on disk.
    if not FHanded then
    begin
      if ReachServiceRunning and RequestServiceUpdate then
      begin
        FHanded := True;
        FHandedAt := TThread.GetTickCount64;
        Log('build ' + IntToStr(FReadyBuild) + ': ' + Dir + ' needs administrator ' +
          'rights; the Reach Support Agent service installs it');
      end
      else
      begin
        FGaveUp := True;
        Log('build ' + IntToStr(FReadyBuild) + ' waits: ' + Dir + ' cannot be written ' +
          'without administrator rights');
      end;
      Exit;
    end;
    if OwnBuildNumber >= FReadyBuild then
    begin
      // In place: the downloaded copy is not needed
      try
        DeleteFile(FReadyFile);
      except
      end;
      Log(Format('build %d installed by the service (was %d); restarting',
        [FReadyBuild, FOwnBuild]));
      Exit(StartNewCopy(Exe, Dir, AParams));
    end;
    if TThread.GetTickCount64 - FHandedAt > ServiceWaitMs then
    begin
      FGaveUp := True;
      Fail('build ' + IntToStr(FReadyBuild) + ': the Reach Out service did not install ' +
        'it; ReachService.log in C:\ProgramData\Reach says why');
    end;
    Exit;
  end;
  NewExe := Dir + 'Reach.new.exe';
  OldExe := Dir + 'Reach.old.exe';
  try
    // A customer's own Reach Out keeps its server and company name
    Config := ReadEmbeddedText(Exe);
    if Config <> '' then
      WriteEmbeddedExe(FReadyFile, NewExe, Config)
    else
      TFile.Copy(FReadyFile, NewExe, True);
    // An older Reach.old.exe may still run (another user): pick a free name
    if FileExists(OldExe) and not DeleteFile(OldExe) then
      OldExe := Dir + Format('Reach.old%d.exe', [GetTickCount]);
    if not RenameFile(Exe, OldExe) then
      raise Exception.Create('Reach.exe could not be renamed: ' + WinError(GetLastError));
    if not RenameFile(NewExe, Exe) then
    begin
      Code := GetLastError;
      RenameFile(OldExe, Exe);  // put the running one back
      raise Exception.Create('the new Reach.exe could not be put in place: ' +
        WinError(Code));
    end;
  except
    on E: Exception do
    begin
      DeleteFile(NewExe);
      FGaveUp := True;
      Fail('could not install build ' + IntToStr(FReadyBuild) + ' in ' + Dir + ': ' +
        E.Message);
      Exit;
    end;
  end;
  try
    DeleteFile(FReadyFile);
  except
  end;
  Log(Format('build %d installed (was %d); restarting', [FReadyBuild, FOwnBuild]));
  Result := StartNewCopy(Exe, Dir, AParams);
end;

function TUpdater.InstallElevated(const AParams: string): Boolean;
var
  Info: TShellExecuteInfo;
  Code: DWORD;
  Exe, Dir, Params: string;
begin
  Result := False;
  if not Ready then
    Exit;
  Exe := GExePath;
  Dir := ExeDir;
  if CanWriteHere(Dir) then
    Exit(Install(AParams));  // no administrator needed
  if OwnBuildNumber >= FReadyBuild then
    Exit(StartNewCopy(Exe, Dir, AParams));  // already in place (the service did it)
  Log(Format('build %d: asking for administrator rights to install it in %s',
    [FReadyBuild, Dir]));
  Params := '/applyupdate "' + Exe + '"';
  FillChar(Info, SizeOf(Info), 0);
  Info.cbSize := SizeOf(Info);
  Info.fMask := SEE_MASK_NOCLOSEPROCESS;
  Info.lpVerb := 'runas';
  Info.lpFile := PChar(FReadyFile);
  Info.lpParameters := PChar(Params);
  Info.nShow := SW_HIDE;
  if not ShellExecuteEx(@Info) or (Info.hProcess = 0) then
  begin
    Code := GetLastError;
    if Code = ERROR_CANCELLED then
      Fail('build ' + IntToStr(FReadyBuild) + ' not installed: the Windows administrator ' +
        'prompt was cancelled or not answered')
    else
      Fail('build ' + IntToStr(FReadyBuild) + ' not installed: the new Reach.exe could ' +
        'not be started as administrator: ' + WinError(Code));
    Exit;
  end;
  try
    // It only copies a file: a few seconds at most
    WaitForSingleObject(Info.hProcess, 60000);
    if not GetExitCodeProcess(Info.hProcess, Code) then
      Code := 1;
  finally
    CloseHandle(Info.hProcess);
  end;
  if (Code <> 0) or (OwnBuildNumber < FReadyBuild) then
  begin
    if Code = STILL_ACTIVE then
      Fail(Format('build %d was not put in place in %s within a minute',
        [FReadyBuild, Dir]))
    else if Code > 1 then
      // /applyupdate exits with the Windows error that stopped it
      Fail(Format('build %d could not be put in place in %s: %s',
        [FReadyBuild, Dir, WinError(Code)]))
    else
      Fail(Format('build %d could not be put in place in %s (code %d)',
        [FReadyBuild, Dir, Code]));
    Exit;
  end;
  try
    DeleteFile(FReadyFile);
  except
  end;
  Log(Format('build %d installed (was %d); restarting', [FReadyBuild, FOwnBuild]));
  // The support service restarts itself on the new build by itself (it looks
  // for a newer Reach.exe on disk every minute)
  Result := StartNewCopy(Exe, Dir, AParams);
end;

function TUpdater.InstallNow(const AParams: string): TInstallNow;
var
  Dir: string;
begin
  Result := inFailed;
  FLastError := '';
  // A click is a new try, also after an earlier attempt gave up
  if not FEnabled or (FReadyFile = '') or not FileExists(FReadyFile) then
  begin
    FLastError := 'no checked new version is waiting';
    Exit;
  end;
  FGaveUp := False;
  Dir := ExeDir;
  if CanWriteHere(Dir) then
  begin
    if Install(AParams) then
      Result := inRestart;
    Exit;
  end;
  if OwnBuildNumber >= FReadyBuild then
  begin
    // Already in place (the service did it): start it
    if StartNewCopy(GExePath, Dir, AParams) then
      Result := inRestart
    else
      FLastError := 'the new Reach Out did not start';
    Exit;
  end;
  // Program Files: the support service, without a Windows prompt
  if FHanded and (TThread.GetTickCount64 - FHandedAt < ServiceTryMs) then
    Exit(inService);  // asked a moment ago: it is on it
  if not FHanded and ReachServiceRunning and RequestServiceUpdate then
  begin
    FHanded := True;
    FHandedAt := TThread.GetTickCount64;
    Log('build ' + IntToStr(FReadyBuild) + ': Install now; the Reach Support Agent ' +
      'service installs it in ' + Dir);
    Exit(inService);
  end;
  // No service, or it did not manage: administrator rights (one prompt)
  if FHanded then
    Log('build ' + IntToStr(FReadyBuild) + ': the service has not installed it; ' +
      'asking for administrator rights instead');
  if InstallElevated(AParams) then
    Exit(inRestart);
  // Prompt cancelled or failed: the service once more, if it can be asked now
  if not FHanded and RequestServiceUpdate then
  begin
    FHanded := True;
    FHandedAt := TThread.GetTickCount64;
    Log('build ' + IntToStr(FReadyBuild) + ': handed to the Reach Support Agent ' +
      'service after all');
    FLastError := '';
    Exit(inService);
  end;
end;

function HandleApplyUpdate: Boolean;
var
  I: Integer;
  Target, Dir, NewExe, OldExe, Config: string;
  Tries: Integer;
  Err: DWORD;
begin
  Result := False;
  Err := 0;
  Target := '';
  for I := 1 to ParamCount - 1 do
    if SameText(ParamStr(I), '/applyupdate') then
    begin
      Target := ParamStr(I + 1);
      Result := True;
      Break;
    end;
  if not Result then
    Exit;
  ExitCode := 1;
  // Only ever a Reach.exe, never this very file
  if not SameText(ExtractFileName(Target), 'Reach.exe') or not FileExists(Target) or
     SameText(ExpandFileName(Target), ExpandFileName(ParamStr(0))) then
    Exit;
  Dir := IncludeTrailingPathDelimiter(ExtractFilePath(Target));
  NewExe := Dir + 'Reach.new.exe';
  OldExe := Dir + 'Reach.old.exe';
  try
    // A customer's own Reach Out keeps its server and company name
    Config := ReadEmbeddedText(Target);
    if Config <> '' then
      WriteEmbeddedExe(ParamStr(0), NewExe, Config)
    else
      TFile.Copy(ParamStr(0), NewExe, True);
    if FileExists(OldExe) and not DeleteFile(OldExe) then
      OldExe := Dir + Format('Reach.old%d.exe', [GetTickCount]);
    // The running Reach.exe may be renamed (not replaced) while it runs
    Tries := 0;
    while not RenameFile(Target, OldExe) do
    begin
      Inc(Tries);
      if Tries > 20 then
      begin
        Err := GetLastError;
        raise Exception.Create(SysErrorMessage(Err));
      end;
      Sleep(250);
    end;
    if not RenameFile(NewExe, Target) then
    begin
      Err := GetLastError;
      RenameFile(OldExe, Target);  // put the old one back
      raise Exception.Create(SysErrorMessage(Err));
    end;
    ExitCode := 0;
  except
    on E: Exception do
    begin
      DeleteFile(NewExe);
      // The Windows error for the Reach Out that asked (InstallElevated)
      if (Err = 0) and (E is EOSError) then
        Err := EOSError(E).ErrorCode;
      if Err > 1 then
        ExitCode := Err;
    end;
  end;
end;

function TUpdater.StartNewCopy(const AExe, ADir, AParams: string): Boolean;
begin
  // The new one waits until this one has quit, so the two never hold the same ID
  Result := ShellExecute(0, 'open', PChar(AExe), PChar(Trim(AParams + ' /noadmin /waitpid:' +
    IntToStr(GetCurrentProcessId))), PChar(ADir), SW_SHOWNORMAL) > 32;
  if not Result then
    Log('the new Reach Out did not start; it starts next time');
end;

initialization
  GExePath := ParamStr(0);

end.
