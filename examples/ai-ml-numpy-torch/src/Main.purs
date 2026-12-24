module Main where

import Prelude

import Effect (Effect)
import Effect.Console (log)

foreign import data Tensor1D :: Type

foreign import backendName :: String
foreign import fromNumbers :: Array Number -> Tensor1D
foreign import dot :: Tensor1D -> Tensor1D -> Number
foreign import l2Norm :: Tensor1D -> Number
foreign import softmax :: Tensor1D -> Array Number

cosineSimilarity :: Tensor1D -> Tensor1D -> Number
cosineSimilarity a b =
  let
    denom = l2Norm a * l2Norm b
  in
    if denom == 0.0 then 0.0 else dot a b / denom

main :: Effect Unit
main = do
  let
    q = fromNumbers [ 1.0, 2.0, 3.0, 4.0 ]
    k1 = fromNumbers [ 1.0, 2.0, 3.0, 4.0 ]
    k2 = fromNumbers [ 4.0, 3.0, 2.0, 1.0 ]
    scores = fromNumbers [ cosineSimilarity q k1, cosineSimilarity q k2 ]
    probs = softmax scores
  log ("Numeric backend: " <> backendName)
  log ("cos(q, k1) = " <> show (cosineSimilarity q k1))
  log ("cos(q, k2) = " <> show (cosineSimilarity q k2))
  log ("attention weights = " <> show probs)
