; Charkle Windows NSIS installer hooks (Tauri v2 `bundle.windows.nsis.installerHooks`).
; Executed inside `Section Install` immediately before `CheckIfAppIsRunning` and file extraction.
!macro NSIS_HOOK_PREINSTALL
  Push $0
  Push $1
  Push $R9

  ; When launched by Charkle's in-app updater (`/P /UPDATE /R /WAITPID=<pid>`),
  ; wait cleanly for the exiting Charkle process handle before Restart Manager runs.
  ; This eliminates the `RmShutdown` race while `charkle-desktop.exe` finishes closing.
  ${GetOptions} $CMDLINE "/WAITPID=" $R9
  ${IfNot} ${Errors}
  ${AndIf} $R9 != ""
    IntOp $1 $R9 + 0
    ${If} $1 > 0
      ; OpenProcess(SYNCHRONIZE = 0x00100000, bInheritHandle = 0, dwProcessId = $1)
      System::Call 'kernel32::OpenProcess(i 0x00100000, i 0, i r1) p .r0'
      ${If} $0 P<> 0
        ; Wait up to 10 seconds for the previous Charkle instance to exit cleanly.
        System::Call 'kernel32::WaitForSingleObject(p r0, i 10000) i .r1'
        System::Call 'kernel32::CloseHandle(p r0)'
        ; Give Windows a brief settle window to release mapped executable sections.
        Sleep 250
      ${EndIf}
    ${EndIf}
  ${EndIf}

  Pop $R9
  Pop $1
  Pop $0

  ; During passive/in-place updates, also stop any running bundled `charkle-cli.exe`
  ; sidecar in `$INSTDIR` so overwriting `charkle-cli.exe` never stalls on a file lock.
  ${If} $PassiveMode = 1
  ${OrIf} $UpdateMode = 1
    ${If} ${FileExists} "$INSTDIR\charkle-cli.exe"
      !insertmacro CheckIfAppIsRunning "$INSTDIR\charkle-cli.exe" "Charkle CLI"
    ${EndIf}
  ${EndIf}
!macroend
