#include <CommonCrypto/CommonCrypto.h>

int aes_cbc_decrypt(const uint8_t *key, int keyLen,
                    const uint8_t *iv,
                    const uint8_t *in, int inLen,
                    uint8_t *out, int outAvail, int *outLen) {
    size_t moved = 0;
    int r = (int)CCCrypt(kCCDecrypt, kCCAlgorithmAES, kCCOptionPKCS7Padding,
                         key, (size_t)keyLen, iv, in, (size_t)inLen,
                         out, (size_t)outAvail, &moved);
    *outLen = (int)moved;
    return r;
}
