"""Stdlib-only Ed25519 signing (RFC 8032, section 6) for the livehook.

The livehook runs on a stock pinned Python image, so it cannot import the
`cryptography` wheel. It signs at most once per cache window; this reference
arithmetic is not constant-time, which is acceptable for one signature every
ten minutes over a coarse public payload. Verification on GitHub Pages uses
`cryptography`, and the tests cross-check both implementations.
"""
from __future__ import annotations

import hashlib

P = 2 ** 255 - 19
Q = 2 ** 252 + 27742317777372353535851937790883648493
D = -121665 * pow(121666, P - 2, P) % P
SQRT_M1 = pow(2, (P - 1) // 4, P)


def _inv(x: int) -> int:
    return pow(x, P - 2, P)


def _recover_x(y: int, sign: int) -> int:
    x2 = (y * y - 1) * _inv(D * y * y + 1)
    x = pow(x2, (P + 3) // 8, P)
    if (x * x - x2) % P:
        x = x * SQRT_M1 % P
    if (x & 1) != sign:
        x = P - x
    return x


_GY = 4 * _inv(5) % P
_GX = _recover_x(_GY, 0)
G = (_GX, _GY, 1, _GX * _GY % P)


def _add(a, b):
    e1, f1 = (a[1] - a[0]) * (b[1] - b[0]) % P, (a[1] + a[0]) * (b[1] + b[0]) % P
    c, d = 2 * a[3] * b[3] * D % P, 2 * a[2] * b[2] % P
    e, f, g, h = f1 - e1, d - c, d + c, f1 + e1
    return (e * f, g * h, f * g, e * h)


def _mul(s: int, point):
    result = (0, 1, 1, 0)
    while s > 0:
        if s & 1:
            result = _add(result, point)
        point = _add(point, point)
        s >>= 1
    return result


def _compress(point) -> bytes:
    zinv = _inv(point[2])
    x, y = point[0] * zinv % P, point[1] * zinv % P
    return int.to_bytes(y | ((x & 1) << 255), 32, 'little')


def _expand(seed: bytes):
    if len(seed) != 32:
        raise ValueError('Ed25519 seed must be 32 bytes')
    digest = hashlib.sha512(seed).digest()
    a = int.from_bytes(digest[:32], 'little')
    a &= (1 << 254) - 8
    a |= 1 << 254
    return a, digest[32:]


def _hash_mod_q(data: bytes) -> int:
    return int.from_bytes(hashlib.sha512(data).digest(), 'little') % Q


class SigningKey:
    """Same `sign(payload) -> bytes` shape as cryptography's Ed25519PrivateKey."""

    def __init__(self, seed: bytes):
        self._a, self._prefix = _expand(seed)
        self.public_bytes = _compress(_mul(self._a, G))

    def sign(self, message: bytes) -> bytes:
        r = _hash_mod_q(self._prefix + message)
        big_r = _compress(_mul(r, G))
        h = _hash_mod_q(big_r + self.public_bytes + message)
        return big_r + int.to_bytes((r + h * self._a) % Q, 32, 'little')
