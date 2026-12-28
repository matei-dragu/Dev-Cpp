#include <windows.h>

// This executable has no resource script. WinLibs supplies the default manifest.
int main(void) {
    HRSRC manifest = FindResource(NULL, MAKEINTRESOURCE(1), RT_MANIFEST);
    return manifest && SizeofResource(NULL, manifest) > 0 ? 0 : 1;
}
