; Erstinstallation unter Windows; danach aktualisiert sich StageSync selbst (update/src/home.rs).
;   makensis -DVERSION=0.2.0 -DSRC=<Ordner stagesync> -DREDIST=<vc_redist.x64.exe> -DOUT=<setup.exe> installer.nsi
; Für den Benutzer, nach %LOCALAPPDATA%: so braucht auch das Aktualisieren keine Administratorrechte.
Unicode true
Name          "StageSync ${VERSION}"
OutFile       "${OUT}"
InstallDir    "$LOCALAPPDATA\StageSync\app"
InstallDirRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\StageSync" "InstallLocation"
RequestExecutionLevel user
SetCompressor /SOLID lzma

!include "MUI2.nsh"
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "German"
!insertmacro MUI_LANGUAGE "English"

!define KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\StageSync"

Section "StageSync"
  ; Die neue Version kommt neben die alten; laufende Programme stört das nicht.
  RMDir /r "$INSTDIR\versionen\${VERSION}"
  SetOutPath "$INSTDIR\versionen"
  File /r "${SRC}\versionen\*.*"
  SetOutPath "$INSTDIR"
  SetOverwrite try
  File "${SRC}\stagectl.exe"
  File "${SRC}\StageSync.exe"
  SetOverwrite on
  File "${SRC}\start-show.cmd"
  File "${SRC}\start-bild.cmd"
  File "${SRC}\stagesync.ico"
  Delete "$INSTDIR\probe"
  IfFileExists "$INSTDIR\aktuell" 0 +3
    Delete "$INSTDIR\vorher"
    Rename "$INSTDIR\aktuell" "$INSTDIR\vorher"
  File "${SRC}\aktuell"

  File "${REDIST}"
  ExecShellWait "" '"$INSTDIR\vc_redist.x64.exe"' "/install /quiet /norestart"
  Delete "$INSTDIR\vc_redist.x64.exe"

  WriteRegStr HKCU "${KEY}" "DisplayName" "StageSync"
  WriteRegStr HKCU "${KEY}" "DisplayIcon" "$INSTDIR\stagesync.ico"
  WriteRegStr HKCU "${KEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${KEY}" "UninstallString" '"$INSTDIR\uninstall.exe"'
  WriteUninstaller "$INSTDIR\uninstall.exe"
  CreateDirectory "$SMPROGRAMS\StageSync"
  CreateShortcut "$SMPROGRAMS\StageSync\StageSync.lnk" "$INSTDIR\StageSync.exe" "" "$INSTDIR\stagesync.ico"
  CreateShortcut "$SMPROGRAMS\StageSync\StageSync Server.lnk" "$INSTDIR\start-show.cmd" "" "$INSTDIR\stagesync.ico"
  CreateShortcut "$SMPROGRAMS\StageSync\StageSync Bildausgabe.lnk" "$INSTDIR\start-bild.cmd" "" "$INSTDIR\stagesync.ico"
  CreateShortcut "$DESKTOP\StageSync.lnk" "$INSTDIR\StageSync.exe" "" "$INSTDIR\stagesync.ico"
SectionEnd

; Shows und Spielort (%LOCALAPPDATA%\StageSync\data) bleiben. Nur Eigenes löschen: der Ordner ist frei wählbar.
Section "Uninstall"
  RMDir /r "$INSTDIR\versionen"
  RMDir /r "$INSTDIR\paket"
  Delete "$INSTDIR\stagectl.exe"
  Delete "$INSTDIR\StageSync.exe"
  Delete "$INSTDIR\*.exe.alt"
  Delete "$INSTDIR\start-show.cmd"
  Delete "$INSTDIR\start-bild.cmd"
  Delete "$INSTDIR\stagesync.ico"
  Delete "$INSTDIR\aktuell"
  Delete "$INSTDIR\vorher"
  Delete "$INSTDIR\probe"
  Delete "$INSTDIR\zurueck"
  Delete "$INSTDIR\uninstall.exe"
  RMDir "$INSTDIR"
  RMDir /r "$SMPROGRAMS\StageSync"
  Delete "$DESKTOP\StageSync.lnk"
  DeleteRegKey HKCU "${KEY}"
SectionEnd
