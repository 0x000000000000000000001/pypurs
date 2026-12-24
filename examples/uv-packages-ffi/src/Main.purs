module Main where

import Prelude

import Effect (Effect)
import Effect.Console (log)

foreign import encodeRecord :: { service :: String, ok :: Boolean, count :: Int } -> String
foreign import encoderName :: String

main :: Effect Unit
main = do
  let payload = encodeRecord { service: "pypurs-uv", ok: true, count: 3 }
  log ("Encoder: " <> encoderName)
  log ("JSON: " <> payload)
