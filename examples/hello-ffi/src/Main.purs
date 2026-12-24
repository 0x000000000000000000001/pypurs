module Main where

import Prelude

import Effect (Effect)
import Effect.Aff (launchAff_)
import Effect.Aff.Compat (EffectFnAff, fromEffectFnAff)
import Effect.Class (liftEffect)
import Effect.Console (log)

foreign import version :: String
foreign import formatGreeting :: String -> Int -> String
foreign import currentPlatform :: Effect String
foreign import delayedEchoImpl :: Int -> String -> EffectFnAff String
foreign import from :: String -> String

delayedEcho :: Int -> String -> _
delayedEcho ms msg = fromEffectFnAff (delayedEchoImpl ms msg)

main :: Effect Unit
main = launchAff_ do
  plat <- liftEffect currentPlatform
  liftEffect $ log ("pypurs hello-ffi v" <> version <> " on " <> plat)
  liftEffect $ log (formatGreeting "Python" 312)
  liftEffect $ log (from "PureScript")
  echoed <- delayedEcho 5 "async hello via asyncio"
  liftEffect $ log echoed
