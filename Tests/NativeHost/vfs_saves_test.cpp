// Host-side check (no Xcode needed):  g++ -std=c++17 -ISources/FarlandOrig Tests/NativeHost/vfs_saves_test.cpp Sources/FarlandOrig/vfs.cpp -o /tmp/vfs_test && /tmp/vfs_test
#include "vfs.h"
#include <cassert>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <sys/stat.h>
using namespace ftorig;
static void put(const std::string& p, const std::string& d) { std::ofstream f(p, std::ios::binary); f << d; }
int main() {
    system("rm -rf /tmp/vt && mkdir -p /tmp/vt/game/SAVE /tmp/vt/game/DATA /tmp/vt/saves");
    put("/tmp/vt/game/SAVE/SAVE00.DAT", "PCSAVE");
    put("/tmp/vt/game/DATA/RACE.DAT", "RACE");
    GameVfs v; v.set_roots("/tmp/vt/game", "/tmp/vt/saves");
    std::vector<uint8_t> b;
    // 1) PC save inside the game folder is not visible, normal data still is (any slash / case / drive spelling)
    assert(!v.read_file("SAVE\\SAVE00.DAT", b));
    assert(!v.read_file(".\\save\\save00.dat", b));
    assert(!v.read_file("C:\\FT\\SAVE\\SAVE00.DAT", b));
    assert(v.read_file("DATA\\RACE.DAT", b) && b.size() == 4);
    // 2) a save written by the game lands in save_root/SAVE and is read back from there
    const uint8_t d[] = {1,2,3};
    assert(v.write_file("SAVE\\SAVE00.DAT", d, 3));
    struct stat st; assert(stat("/tmp/vt/saves/SAVE/SAVE00.DAT", &st) == 0);
    assert(v.read_file("SAVE\\SAVE00.DAT", b) && b.size() == 3 && b[0] == 1);
    // 3) the shipped PC save was never touched
    std::ifstream f("/tmp/vt/game/SAVE/SAVE00.DAT"); std::string s((std::istreambuf_iterator<char>(f)), {}); assert(s == "PCSAVE");
    // 4) opt-out keeps the old behaviour
    GameVfs w; w.set_roots("/tmp/vt/game", "/tmp/vt/saves2"); w.set_ignore_game_saves(false);
    assert(w.read_file("SAVE\\SAVE00.DAT", b) && b.size() == 6);
    printf("vfs ok\n");
}
