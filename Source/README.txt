1. Compiling devcpp.exe for Matei Dev-Cpp 7.x (unreleased)

Prerequisites
-------------

Setup, devcpp.exe (including portable mode) and Packman.exe require
Windows 10 or later. Desktop testing on Windows 10 is pending.

The automated 7.x build has been tested on Windows 11 x64 with Delphi 13
Community Edition, the Win32 VCL tools and 64-bit PowerShell 7. Both
devcpp.exe and Packman.exe are 32-bit applications.

For a manual build, use Delphi 10.4 or later with the Win32 VCL tools.
Run the dependency checks below from the repository root in Windows
PowerShell 5.1 or PowerShell 7.

The script uses the Delphi installation selected by BDS, or the newest
registered installation with a Win32 compiler. Use -BdsRoot to select a
specific RAD Studio installation and -BdsCommonDir to override the shared
directory containing Styles.

Checking and preparing dependencies
-----------------------------------

By default, the script checks only the IDE. To check its eight VCL styles
and four compiled resources without changing any files, run

    .\scripts\Install-Dependencies.ps1 -CheckOnly

Run the script without flags to build missing or outdated resources locally.
It reports missing styles and leaves package installation to you.

    .\scripts\Install-Dependencies.ps1

Delphi's Borland Resource Compiler (brcc32.exe) compiles DefaultFiles.rc,
Icons.rc, DevCppVersion.rc and VCL\vcl-styles-utils\Common\AwesomeFont.RC
under Source.
The build embeds the resulting .res files in devcpp.exe. If brcc32.exe
produces an empty resource, try a shorter checkout path.

The complete build includes Packman and requires 12 distinct VCL styles
and six compiled resources. Packman adds Windows10Blue.vsf,
Windows10Dark.vsf, Windows10Green.vsf and Windows10Purple.vsf, plus
PackmanIcons.res and PackmanVersion.res under Source\Tools\Packman.
To check both projects, run

    .\scripts\Install-Dependencies.ps1 -Project All -CheckOnly

This checks resources in the source tree. Build-All.ps1 compiles them in
an isolated copy, so a successful build can still leave these files
missing from the source tree.

Release versions
----------------

Edit installer\release.yaml to change the product name, installer filename
prefix or versions. Set product.name for visible labels and product.slug
for filenames. The optional product.windowTitle overrides only the IDE title.
With distribution dependencies installed, refresh the manual build defaults
in PowerShell 7.

    .\scripts\Sync-ReleaseMetadata.ps1
    .\scripts\Test-ReleaseMetadata.ps1
    .\scripts\Test-ToolchainMetadata.ps1

Source\Release.inc supplies the application captions. DevCppVersion.rc
and Tools\Packman\PackmanVersion.rc store the Windows versions separately
from Delphi's automatic version fields. Leave the automatic fields disabled
so a display version such as 7.0.0-dev can use numeric file version 7.0.0.0.
The sync command also updates installer\ReleaseVersion.nsh for manual NSIS
builds. Normal builds generate these files in their isolated copies.

To inspect available and planned Windows installer filenames, run

    .\scripts\Build-Installer.ps1 -List | Format-Table -Wrap

The default NSIS installer is no-compiler-no-fonts. Choose no-compiler,
w64devkit or winlibs with the -fonts or -no-fonts suffix. To build the IDE,
Packman and an installer, run one of these commands.

    .\scripts\Build-All.ps1 -Variant w64devkit-no-fonts
    .\scripts\Build-All.ps1 -Variant winlibs-fonts

With verified Delphi outputs, package just the installer by running

    .\scripts\Build-Installer.ps1 -Variant w64devkit-no-fonts -Offline
    .\scripts\Build-Installer.ps1 -Variant winlibs-fonts -Offline

For a disposable test with the helpers built and WinLibs staged, run

    .\scripts\Test-Installer.ps1 -Variant winlibs-fonts -FastPackaging

Full pull request checks use this switch. It stores files uncompressed
when they fit safely below the NSIS size limit and uses zlib otherwise.
Allow about 2 GB for the temporary WinLibs installer. Local tests without
the switch and pushes to master use release compression. Manual Full runs
also use release compression unless you select "Use pull request packaging".

The font variants install Heebo Regular, Source Code Pro Regular and both
licenses under BundledFonts beside devcpp.exe. BundledFonts.pas loads them
privately before the IDE reads settings. Windows fonts stay unchanged.

The compiler kits require Windows x64 and install toolchains\w64devkit or
toolchains\winlibs beside devcpp.exe. WinLibs includes x86 and x64 builds
for UCRT only. Staging adds a GCC specs file to each WinLibs
16.2.0-r3 package so the linker finds default-manifest.o in paths with
spaces. The build tests both targets from an extracted directory named
Installed Dev-Cpp without running setup. The other compiler kits and all
MSI packages remain planned. See the root README for the build matrix,
upgrade restrictions and redistribution checklist.

Use <PRODUCT_NAME> in translated interface strings. MultiLangSupport.pas
expands the placeholder after selecting a translation or its English fallback.
Keep the existing language file encoding, numeric keys and format arguments.
Preserve historical credits, project URLs and the existing configuration path.

Staging compiler payloads
-------------------------

Use PowerShell 7 and the local YAML parser to prepare compiler files from
verified release archives. Run these commands from the repository root.

    .\scripts\Stage-Toolchains.ps1 -List
    .\scripts\Stage-Toolchains.ps1 -Variant all-compilers-no-fonts
    .\scripts\Stage-Toolchains.ps1 -Variant all-compilers-no-fonts -CheckOnly

WinLibs and MinGW-Builds ship UCRT only. Both retain ucrt\x86 and ucrt\x64
under payload\toolchains\<id> and the default-runtime.txt marker.
w64devkit and TDM-GCC retain MSVCRT and both target architectures.

Uninstall older dual-runtime WinLibs kits before upgrading. Keep settings
when prompted. Existing profiles retain their indices. If a saved MSVCRT
compiler is missing, rescan in Tools > Compiler Options, select UCRT for
the IDE and affected projects, then clean and rebuild objects and libraries.

Each pair of variants shares the payload and manifest.json under
build\staging\<id>-no-fonts. The Stage column of -List identifies the
directory. Use -Offline to require cached archives. To update
from the old layout, run .\scripts\Install-Toolchains.ps1 -All followed by
.\scripts\Stage-Toolchains.ps1 -All -Offline -Force. On 64-bit Windows,
test all 8 compiler targets directly from the combined payload.

    .\scripts\Test-Toolchains.ps1 -StagedVariant all-compilers-no-fonts

Staging is independent of the Delphi build and does not create installers.

VCL styles and GetIt
--------------------

Matei Dev-Cpp requires eight .vsf files under $(BDSCOMMONDIR)\Styles.
Delphi 13 Community Edition includes Glossy.vsf, Light.vsf, Windows10.vsf
and Windows10SlateGray.vsf. The other four are available through GetIt.

    Style file                  GetIt package ID
    Calypso.vsf                 VCLStyle-Calypso
    FlatUILight.vsf             VCLStyle-FlatUILight
    Windows10BlackPearl.vsf     VCLStyle-Windows10BlackPearl
    Windows10BlueWhale.vsf      VCLStyle-Windows10BlueWhale

Install missing styles in Delphi's GetIt Package Manager, or review the
package licenses and run the following command to accept them and install
the missing packages. This also prepares the local resources.

    .\scripts\Install-Dependencies.ps1 -AcceptLicenses

GetIt 7 can fail on broad catalog searches or when its output is redirected.
The script uses the package IDs above directly. Run it in a console without
piping its output. If installation fails, search for the individual style
in the IDE and select the VCL package.

After installation, run the script again with -CheckOnly. In PowerShell,
$LASTEXITCODE gives the result.

    0   All required styles and resources are ready.
    1   One or more dependencies still need attention.
    2   The script could not locate Delphi or read the project configuration.

Style migration in 7.x
----------------------

Light replaces Material Patterns Blue. Both the first-run wizard and the
Appearance tab show a Light preview. Saved index 8 now selects Light without
any changes to user settings. Flat UI Light remains at index 7 and still
requires its own GetIt package.

The runtime fallback to Windows Classic handles unavailable styles and
invalid indexes. The build still requires all eight .vsf files.

The Windows VCL build uses $(BDSCOMMONDIR)\Styles\Light.vsf. A future
FireMonkey port should use the separate Light.Style format and keep index 8.

Building in Delphi
------------------

	1) For form designer support, compile and install the following packages.
		Source\VCL\DevCpp.dpk
		Source\VCL\SynEdit\Packages\Sydney\Delphi\SynEditDelphi.groupproj
		Source\VCL\ClassBrowsing\ClassBrowsing.dpk
		Source\VCL\SVGIconImageList\Packages\D10_4\SVGIconImageListGroupPackages.groupproj

	2) Open Source\devcpp.dproj. Select Win32 and Release, then choose
	   Project > Build devcpp. The IDE writes devcpp.exe and devcpp.map to
	   build\delphi\Win32\Release under the repository root. Debug builds
	   use build\delphi\Win32\Debug. Packman uses the same output folders.

	   To build both applications and stage runtime assets from PowerShell 7,
	   run .\scripts\Build-Delphi.ps1. Use .\scripts\Build-All.ps1 to build
	   the helpers and verified installer as well. See the root README for
	   prerequisites and packaging instructions.

	3) It is advisable to run CleanSource.bat before committing work, when you
	   get errors complaining about old versions of code or when you want to 
	   diff the source folder.

Testing the Windows version requirement
---------------------------------------

Run .\scripts\Build-Delphi.ps1 -TestDiscovery to exercise the version
boundary, compiler profiles and private fonts without opening the IDE.

For desktop tests, use the same local Build-All.ps1 installer and
all-compilers-no-fonts payload. CI uses test programs in place of the
IDE and Packman. Take a snapshot before each test.

On Windows 11 x64 and Windows 10 x64, use the following checks.

1) Verify the installer checksum, install the IDE and launch devcpp.exe
   and Packman.exe. Create a project, save it and reopen it after restart.
2) In Tools > Compiler Options, choose "Add compiler profiles from a
   folder" and select the staged payload's toolchains directory. For
   each distribution and runtime, build and run C and C++ programs for
   x86 and x64, hit a GDB breakpoint and check profiling with gprof.
3) Uninstall and check that the shortcuts and uninstall entry are gone.
   Record the Windows build, installed updates, toolchain versions and
   results for each step. Restore the snapshot before repeating the test.

On offline Windows 7, 8 and 8.1 VMs, confirm that interactive setup stops
before installation and silent setup (/S) exits with code 1150. Check for
unchanged files, shortcuts and uninstall registration. Copy the unpacked
application separately and verify that the IDE, portable mode and Packman
refuse to start before opening their UI or writing configuration.
Leave the uninstaller usable for previous installations.

2. Compiling associated tools

To build the two Win32 C++ helpers from source, run these commands in
PowerShell from the repository root on Windows x64.

    .\scripts\Install-Toolchains.ps1 -Toolchain w64devkit
    .\scripts\Build-Helpers.ps1

The script writes ConsolePauser.exe and devcppPortable.exe to
build\helpers\Win32. Build-Installer.ps1 stages both beside devcpp.exe and
Packman.exe for the installer and the unpacked Win32 Release directory.

	1) ConsolePauser.exe. This needs to be put in the root directory next to
	   devcpp.exe. This executable is launched by devcpp.exe when a console 
	   program is run and the option "Pause console programs after return" is
	   enabled in Environment Options. This file can be compiled using
	   Source\Tools\ConsolePauser\ConsolePauser.dev
	   
	2) devcppPortable.exe. This file should be provided with all builds of
	   Matei Dev-Cpp (including nonportable builds) and placed in the root
	   directory. Launching this executable will run devcpp.exe and tell it to
	   store configuration files in the program directory instead of in
	   %APPDATA%\Dev-Cpp. This file can be compiled using
	   Source\Tools\DevCppPortable\DevCppPortable.dev
	   
	3) Packman.exe provides .pak plugin support through Tools >> Package Manager.
	   Build Source\Tools\Packman\Packman.dproj in Delphi using Win32 Release.
	   
3. Other tools

Other tools provided for legacy reasons or to easy the developer's life are:

	1) GitPush. Automated script that adds, commits, and pushes the current code
	   base to the SourceForge git repo. Please position this executable in the
	   root folder of Dev-C++.
	   
	2) HeywordHighlighter. Used to generate the hash table of function pointers
	   used by SynEditHighlighterCpp.pas to determine if a word is a keyword.
	   
	3) LangCheck. Compares any language file to the english language file and
	   checks for missing entries and formatting options compatibility.
	   
	4) PackMaker (legacy). Used to create PAK extension files.
	   
4. UPX

To decrease the main executable size, the old developers from Bloodshed used a
program called UPX to compress it. Here is a copy of their instructions on how
to use it (I don't, since the mere megabyte you save in size pales to the 330MB
of the provided compiler):

	When compressing with upx (Ultimate Packer for Executables) use:
	
	upx -9 --compress-icons=0 devcpp.exe
	
	Otherwise upx will compress all icons and the file associations will point
	to nonexisting (moved) icons within devcpp.exe
	
5. Shortcut Map

This is a map of the default shortcuts of Matei Dev-Cpp. All Ctrl+(Letter)
combinations are in use, except for the following letters: UJKL. The Shift 
modifier should be added to a shortcut to signify a multiplicated version
of the regular shortcut. The use of Ctrl+Alt+(Key) or Shift+(Key) should be
avoided.

Misc.
-----
F1			Help
Alt+F4		Close
Ctrl+Space	Open Code Completion

Executing/Debugging
-------------------
F2			Goto Breakpoint
F4			Toggle Breakpoint
F5			Start Debug
F6			Stop Debug/Regular
F7			Next Line
F8			Step Line
F9			Compile
F10			Start Regular
F11			Compile and Run Regular
F12			Rebuild
Ctrl+F9		Syntax Check Current File

Editing
-------
Ctrl+Z			Undo
Ctrl+Y			Redo
Ctrl+X			Cut
Ctrl+C			Copy
Ctrl+V			Paste
Ctrl+A			Select All
Ctrl+Q			Swap Header/Source
Ctrl+.			Comment
Ctrl+,			Uncomment
Ctrl+/			Toggle Comment
Ctrl+;			Toggle Inline Comment
Ctrl+T			Add TODO
Ctrl+D			Delete Line
Ctrl+E			Duplicate Line
Tab				Indent
Shift+Tab 		Unindent
Shift+Ctrl+Up	Move Selection Up
Shift+Ctrl+Down	Move Selection Down
Shift+Ctrl+A	Format Current File

Searching
---------
Ctrl+F			Find
Shift+Ctrl+F	Find in Files
Ctrl+R			Replace
Shift+Ctrl+R	Replace in Files
Ctrl+G			Goto Line
Shift+Ctrl+G	Goto Function
Ctrl+I			Incremental Search
Ctrl+M			Swap Editor
F3				Search Again
Shift+F3		Reverse Search Again

Files
-----
Ctrl+N			New File
Ctrl+O			Open File
Ctrl+S			Save File
Shift+Ctrl+S	Save All Files
Ctrl+W			Close File
Shift+Ctrl+W	Close All Files
Ctrl+P			Print File
Ctrl+B			Open Containing Folder

View
----
Ctrl+F11		Toggle Fullscreen
Ctrl+F12		Toggle Fullscreen Bar
Ctrl+Tab		Next Editor
Shift+Ctrl+Tab	Previous Editor

Project
-------
Ctrl+H			Project Options
	
7. Image Map (somewhat outdated)

These are the descriptions of the indices of the menu images lists used in d
Transparent color is selected as the left most pixel of the bottom row.

Menus:
0 = New Project
1 = New Source File/Project New Source File
2 = New Resource/Project Edit Resource/Resource Sheet
3 = New Template
4 = Open
5 = Clear History/Remove Watch
6 = Save File
7 = Save As
8 = Save All
9 = Close File/Close Sheet
10 = Print
11 = Exit
13 = Undo
14 = Redo/Step Over
15 = Cut
16 = Copy
17 = Paste
18 = Insert(edit Menu)/Next Step
19 = Toggle Bookmark
20 = Goto Bookmark
21 = Find/Add Watch/Find Sheet
22 = Replace
23 = Find Next
24 = Goto Line
25 = Project Add File
26 = Project Remove File
27 = Project Options
28 = Compile/Compile Sheet
30 = Rebuild
31 = Run
32 = Debug/Debug Sheet
33 = Compile and Run
34 = Compiler Options/Export (submenu)
35 = Environment Options
36 = Editor Options/Edit Watch
37 = Configure Tools
38 = Full Screen
39 = Next Editor
40 = Previous Editor
41 = Update Check
42 = About
43 = Log Sheet
44 = Toolbars Menu
45 = Full Screen Mode
46 = Help Toolbar Button
47 = Delete Profiling Information
48 = Package Manager
49 = Syntax Check
50 = Close All
51 = Class Browser Class/Struct
52 = Class Browser Method
53 = Class Browser Variable


Gutter Images
0 = Breakpoint
1 = Active Breakpoint
2 = Invalid Breakpoint
3 = ???

Class Browser Images:
0 = Folder
1 = Classes
2 = Private Variables
3 = Protected Variables
4 = Public Variables
5 = Private Methods
6 = Protected Methods
7 = Public Methods
8 = Protected Inherited Methods ???
9 = Public Inherited Methods ???
10 = Protected Inherited Variables ???
11 = Public Inherited Variables ???

Project Images
0 = Root Node
1 = File Node
2 = Run
3 = Recycle Bin ???
4 = Folder Node
5 = Hamburger Icon ???
