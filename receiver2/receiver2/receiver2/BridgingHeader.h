#import <CommonCrypto/CommonCrypto.h>

/// AES-256-CBC 解密（PKCS7 padding）。返回 0=成功。
int aes_cbc_decrypt(const uint8_t *key, int keyLen,
                    const uint8_t *iv,
                    const uint8_t *in, int inLen,
                    uint8_t *out, int outAvail, int *outLen);
