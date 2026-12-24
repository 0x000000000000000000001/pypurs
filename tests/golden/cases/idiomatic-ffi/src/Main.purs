module Main where

foreign import data Effect :: Type -> Type
foreign import data Unit :: Type
foreign import greet :: String -> String
foreign import printLine :: String -> Effect Unit

main :: Effect Unit
main = printLine (greet "world")
