// Stand in for both a console child and the portable IDE. Record the arguments
// in the working directory chosen by the helper, one per line.
#include <cstdio>

int main(int argc, char** argv) {
    FILE* output = std::fopen("args.tmp", "wb");
    if (!output) return 1;
    for (int i = 1; i < argc; ++i) {
        if (std::fprintf(output, "%s\n", argv[i]) < 0) return 2;
    }

    // ShellExecute returns asynchronously. Publish only a complete report.
    if (std::fclose(output) != 0 || std::rename("args.tmp", "args.txt") != 0) return 3;
    return 37;
}
