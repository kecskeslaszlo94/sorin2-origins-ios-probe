// Own deterministic API test. Public fixtures only; no files, network or RNG.
#include "config.h"
#include "aes.h"
#include "modes.h"
#include "sha.h"
#include <cstdio>
#include <cstring>

#if CRYPTOPP_VERSION != 820
#error This probe requires the pinned Crypto++ 8.2.0 headers
#endif
#if !defined(CRYPTOPP_DISABLE_ASM)
#error The first probe requires the scalar Crypto++ configuration
#endif
#if defined(__APPLE__)
#include <TargetConditionals.h>
#if !TARGET_OS_IOS || TARGET_OS_MACCATALYST
#error Expected iOS device or iOS Simulator
#endif
#if !defined(__arm64__) && !defined(__aarch64__)
#error Expected an ARM64 target
#endif
#if __ENVIRONMENT_IPHONE_OS_VERSION_MIN_REQUIRED__ != 180000
#error Expected iOS 18.0 deployment minimum
#endif
static_assert(sizeof(void *) == 8 && sizeof(long) == 8, "Expected Apple LP64");
#elif !defined(ORIGINS_CRYPTOPP_HOST_TEST) || !defined(__linux__)
#error Non-Apple compilation is only for the explicit Linux known-answer test
#endif

int main()
{
    // AES-128 zero key / zero block fixture, unrelated to any game protocol.
    const CryptoPP::byte key[16] = {};
    const CryptoPP::byte iv[16] = {};
    const CryptoPP::byte plain[16] = {};
    const CryptoPP::byte expected[16] = {
        0x66, 0xe9, 0x4b, 0xd4, 0xef, 0x8a, 0x2c, 0x3b,
        0x88, 0x4c, 0xfa, 0x59, 0xca, 0x34, 0x2b, 0x2e
    };
    const CryptoPP::byte shaExpected[32] = {
        0xba, 0x78, 0x16, 0xbf, 0x8f, 0x01, 0xcf, 0xea,
        0x41, 0x41, 0x40, 0xde, 0x5d, 0xae, 0x22, 0x23,
        0xb0, 0x03, 0x61, 0xa3, 0x96, 0x17, 0x7a, 0x9c,
        0xb4, 0x10, 0xff, 0x61, 0xf2, 0x00, 0x15, 0xad
    };
    CryptoPP::byte encrypted[16] = {}, recovered[16] = {}, digest[32] = {};
    try {
        CryptoPP::AES::Encryption encrypt;
        encrypt.SetKey(key, sizeof(key));
        encrypt.ProcessBlock(plain, encrypted);
        if (std::memcmp(encrypted, expected, sizeof(expected))) return 10;
        CryptoPP::AES::Decryption decrypt;
        decrypt.SetKey(key, sizeof(key));
        decrypt.ProcessBlock(encrypted, recovered);
        if (std::memcmp(recovered, plain, sizeof(plain))) return 11;

        CryptoPP::CBC_Mode<CryptoPP::AES>::Encryption cbcEncrypt;
        cbcEncrypt.SetKeyWithIV(key, sizeof(key), iv, sizeof(iv));
        cbcEncrypt.ProcessData(encrypted, plain, sizeof(plain));
        if (std::memcmp(encrypted, expected, sizeof(expected))) return 12;
        CryptoPP::CBC_Mode<CryptoPP::AES>::Decryption cbcDecrypt;
        cbcDecrypt.SetKeyWithIV(key, sizeof(key), iv, sizeof(iv));
        cbcDecrypt.ProcessData(recovered, encrypted, sizeof(encrypted));
        if (std::memcmp(recovered, plain, sizeof(plain))) return 13;

        CryptoPP::SHA256 sha;
        const CryptoPP::byte abc[] = {'a', 'b', 'c'};
        sha.CalculateDigest(digest, abc, sizeof(abc));
        if (std::memcmp(digest, shaExpected, sizeof(shaExpected))) return 14;
    } catch (const CryptoPP::Exception &) {
        std::fputs("Crypto++ API test raised an exception\n", stderr);
        return 20;
    }
    std::puts("Crypto++ 8.2 AES/CBC/SHA256 known-answer PASS");
    return 0;
}
