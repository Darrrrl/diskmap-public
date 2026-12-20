# Diskmap for Windows · preview

Download [Diskmap-Windows-x64.zip](https://github.com/Darrrrl/diskmap-public/releases/download/windows-v0.2.0-preview/Diskmap-Windows-x64.zip), extract the whole folder and open **Diskmap.exe**. It needs Windows 11 x64. The app is not signed, so SmartScreen warns about it. Check the SHA-256 on the release page first.

Every change runs on Windows Server 2025 at GitHub: scanning a million real files, junction loops, long paths, files in use, moving to the Recycle Bin and undo, a switched-off or too small Recycle Bin, Git warnings, the window and the MCP helper. It has not been tried by a person on a Windows 11 PC yet. Use disposable files for your first cleanup.

## Build and launch

1. Install the [.NET 10 SDK for Windows x64](https://dotnet.microsoft.com/download/dotnet/10.0). Git for Windows in its default Program Files location is optional for Git checks.
2. [Download the public source ZIP](https://github.com/Darrrrl/diskmap-public/archive/refs/heads/main.zip) and extract it. Open the **Windows** folder in Terminal with PowerShell.
3. Run the following command after reviewing the script. It runs fixtures, builds the desktop app and helper, then prints the path to Diskmap.exe.

```powershell
.\build.ps1
```

If local script policy prevents launching the script, run these commands directly in that same folder.

```powershell
dotnet run --project Tests -c Release
dotnet publish Desktop -c Release -r win-x64 --self-contained true -p:DebugType=None -o build/app
dotnet publish Mcp -c Release -r win-x64 --self-contained true -p:DebugType=None -o build/app/helper
.\build\app\Diskmap.exe
```

Keep the entire output folder together. The script also makes a portable ZIP in `Windows/build`. Extract before running. For updates, close the app and build the new version into a fresh folder. To uninstall, close it and remove the extracted app and build folders. No admin privileges, service or installer are required.

## First test

Create a disposable test folder in your user profile. Put a small file called `package.json` in it and a few nonempty test files inside a `node_modules` subfolder. Keep a second, unrelated folder next to it.

- Choose the test folder. Compare logical and allocated sizes, hover details, folder clicks, breadcrumbs, filtering, and cancellation. Check Skipped for access errors. Junctions, symlinks, offline files and cloud placeholders should be skipped.
- Review should show the dependency folder. Check the full path and total. Close the review first and verify nothing moved. Only test recycling with disposable data and an enabled Recycle Bin. If you see any permanent deletion prompt, cancel and report it. Check the Recycle Bin, Undo, and unrelated files. Recreate a same-name folder before Undo and verify it refuses to overwrite it.
- Try scanning another drive, a long path, a locked file and a folder with a junction. Verify unavailable recycling fails safely. GitHub's runner scans a million small files in about 19 seconds with 177 MiB of memory. Note how long your own drive takes.
- Old projects use 90 days since last change. Git warnings rely on local refs. App support is review-only and uses unique display names from uninstall records. Ambiguous names are omitted. No uninstall commands run.
- AI review previews the bounded JSON. For MCP, use the displayed local stdio configuration with a resource-aware client. Read `diskmap://review/summary` and test revocation after closing the dialog. Saved copies can persist.

[Report a problem](https://github.com/Darrrrl/diskmap-public/issues/new?template=bug.yml). Issues are public. Remove personal paths, account names, tokens, private project names and file contents before posting.
