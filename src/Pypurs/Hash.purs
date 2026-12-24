-- | Pure SHA-256 content fingerprinting helpers (no compiler layer dependencies).
module Pypurs.Hash
  ( sha256Hex
  ) where

foreign import sha256Hex :: String -> String
