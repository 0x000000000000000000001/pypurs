module Main where

foreign import addInt :: Int -> Int -> Int
foreign import subInt :: Int -> Int -> Int
foreign import lteInt :: Int -> Int -> Boolean

sumTo :: Int -> Int -> Int
sumTo n acc =
  if lteInt n 0 then acc
  else sumTo (subInt n 1) (addInt acc n)
