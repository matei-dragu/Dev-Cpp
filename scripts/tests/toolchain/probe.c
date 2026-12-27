#include <stdio.h>
#include <windows.h>

int main(void) {
    char text[32];
    if (!LoadStringA(GetModuleHandleA(NULL), 101, text, sizeof text)) return 1;
    printf("C %u-bit %s\n", (unsigned)(sizeof(void*) * 8), text);
    return 0;
}
