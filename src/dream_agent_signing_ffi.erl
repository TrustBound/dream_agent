-module(dream_agent_signing_ffi).
-export([hash/1, mac/2, hex/1]).

%% OTP owns all cryptographic operations. Derived keys remain raw bytes.
hash(Data) -> crypto:hash(sha256, Data).
mac(Key, Data) -> crypto:mac(hmac, sha256, Key, Data).
hex(Bytes) -> binary:encode_hex(Bytes, lowercase).
