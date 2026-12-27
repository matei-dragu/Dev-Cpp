#include <iostream>

// GDB must stop here and read the argument before continuing to normal exit.
int checkpoint(int value) {
    return value + 1;
}

int main() {
    int result = checkpoint(41);
    std::cout << "C++ " << sizeof(void*) * 8 << "-bit " << result << '\n';
    return 0;
}
