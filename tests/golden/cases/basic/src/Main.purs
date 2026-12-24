module Main where

data Maybe a = Nothing | Just a

unwrapOr :: forall a. a -> Maybe a -> a
unwrapOr fallback m = case m of
  Nothing -> fallback
  Just x -> x

recordUpdate :: { x :: Int, label :: String } -> { x :: Int, label :: String }
recordUpdate r = r { label = "done" }
