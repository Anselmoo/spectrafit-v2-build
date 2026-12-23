"""Derive a one-run age identity from a secret, for files one job hands to another.

Usage: carry_identity.py CONTEXT   (the secret is read from CARRY_SECRET)

Prints an age X25519 identity (AGE-SECRET-KEY-1...): the 32 key bytes are
HMAC-SHA256(secret, CONTEXT), written in bech32 as age expects. Every job that
holds the secret and knows CONTEXT derives the same identity, so nothing has to
be stored; without the secret the identity cannot be computed. age itself
encrypts and authenticates the file. The caller keeps the output in a private
file. Exit codes: 0 printed, 2 usage error or an empty secret.
"""

# The bech32 code (polymod, bech32) is adapted from the reference implementation
# https://github.com/sipa/bech32/blob/ef0181a25c644e0404180d977da19f7c5d441f89/ref/python/segwit_addr.py
# (specification: BIP 173), which carries this notice:
#
# Copyright (c) 2017, 2020 Pieter Wuille
#
# Permission is hereby granted, free of charge, to any person obtaining a copy
# of this software and associated documentation files (the "Software"), to deal
# in the Software without restriction, including without limitation the rights
# to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
# copies of the Software, and to permit persons to whom the Software is
# furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in
# all copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
# AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
# THE SOFTWARE.

import hashlib
import hmac
import os
import sys

HRP = "age-secret-key-"
CHARSET = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"


def polymod(values):
    """Return the bech32 checksum state after the 5-bit VALUES."""
    chk = 1
    for value in values:
        top = chk >> 25
        chk = (chk & 0x1FFFFFF) << 5 ^ value
        for i, gen in enumerate((0x3B6A57B2, 0x26508E6D, 0x1EA119FA, 0x3D4233DD, 0x2A1462B3)):
            chk ^= gen if (top >> i) & 1 else 0
    return chk


def bech32(hrp, raw):
    """Return the bytes RAW as a bech32 string with the prefix HRP."""
    bits = "".join(f"{byte:08b}" for byte in raw)
    bits += "0" * (-len(bits) % 5)
    data = [int(bits[i : i + 5], 2) for i in range(0, len(bits), 5)]
    head = [ord(c) >> 5 for c in hrp] + [0] + [ord(c) & 31 for c in hrp]
    mod = polymod(head + data + [0] * 6) ^ 1
    data += [(mod >> 5 * (5 - i)) & 31 for i in range(6)]
    return hrp + "1" + "".join(CHARSET[d] for d in data)


def main():
    """Print the identity for CONTEXT and return the exit code."""
    secret = os.environ.get("CARRY_SECRET", "")
    if len(sys.argv) != 2 or not sys.argv[1] or not secret:
        print("usage: CARRY_SECRET=... carry_identity.py CONTEXT", file=sys.stderr)
        return 2
    key = hmac.new(secret.encode(), sys.argv[1].encode(), hashlib.sha256).digest()
    print(bech32(HRP, key).upper())
    return 0


if __name__ == "__main__":
    sys.exit(main())
