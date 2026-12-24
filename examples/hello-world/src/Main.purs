module Main where

import Prelude

import Data.Array as Array
import Effect (Effect)
import Effect.Console (log)

fibonacci :: Int -> Int
fibonacci = go 0 1
  where
  go a _ 0 = a
  go a b n = go b (a + b) (n - 1)

main :: Effect Unit
main = do
  let values = map fibonacci (Array.range 0 10)
  log ("Hello from pypurs! Fibonacci(0..10) = " <> show values)
