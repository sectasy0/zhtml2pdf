#include <cstdlib>
#include <cstdint>
#include <span>

namespace WTF {
    const uint8_t* find8NonASCIIAlignedImpl(std::span<const uint8_t>);
    const char16_t* find16NonASCIIAlignedImpl(std::span<const char16_t>);
}

template<typename Character, typename Search>
static bool check(Search search) {
    for (size_t length = 1; length <= 64; ++length) {
        void* storage = nullptr;

        if (posix_memalign(&storage, 16, length * sizeof(Character))) return false;
        auto* characters = static_cast<Character*>(storage);
        for (size_t i = 0; i < length; ++i) characters[i] = 'a';
        bool valid = search(std::span<const Character>(characters, length)) == nullptr;
        for (size_t i = 0; i < length; ++i) {
            characters[i] = 0x80;
            valid &= search(std::span<const Character>(characters, length)) == characters + i;
            characters[i] = 'a';
        }
        
        std::free(storage);
        if (!valid) return false;
    }
    return true;
}

int main() {
    return check<uint8_t>(WTF::find8NonASCIIAlignedImpl)
        && check<char16_t>(WTF::find16NonASCIIAlignedImpl) ? 0 : 1;
}
