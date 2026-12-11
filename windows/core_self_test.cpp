#include "TrainerCore.hpp"
#include <iostream>
int main(int argc,char** argv) {
    auto path=argc>1 ? trainer::fs::path(argv[1]) : trainer::fs::path("core-self-test.json");
    int result=trainer::runSelfTest(path);
    std::cout << (result==0 ? "Core protocol self-test passed: " : "Core protocol self-test FAILED: ") << path << '\n';
    return result;
}
