module Task.Types where

import Prelude

type Task =
  { id :: Int
  , title :: String
  , done :: Boolean
  }

type NewTask =
  { title :: String
  }
