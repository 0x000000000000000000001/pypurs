module Task.Store
  ( Store
  , open
  , listTasks
  , createTask
  , toggleTask
  , deleteTask
  , close
  ) where

import Prelude

import Data.Maybe (Maybe)
import Data.Nullable (Nullable, toMaybe)
import Effect (Effect)
import Task.Types (Task)

foreign import data Store :: Type

foreign import open :: String -> Effect Store
foreign import listTasks :: Store -> Effect (Array Task)
foreign import createTask :: Store -> String -> Effect Task
foreign import toggleTaskImpl :: Store -> Int -> Effect (Nullable Task)
foreign import deleteTask :: Store -> Int -> Effect Boolean
foreign import close :: Store -> Effect Unit

toggleTask :: Store -> Int -> Effect (Maybe Task)
toggleTask store taskId = map toMaybe (toggleTaskImpl store taskId)
