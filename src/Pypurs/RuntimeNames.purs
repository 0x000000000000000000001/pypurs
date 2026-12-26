-- | Canonical identifiers and runtime helper names shared by PyAst, PyPass, and Printer.
module Pypurs.RuntimeNames
  ( packageDir
  , runtimeModuleName
  , runtimeModuleFile
  , runtimeImportAlias
  , foreignImportAlias
  , unitConst
  , bindingHelper
  , i32Helper
  , intDivHelper
  , intModHelper
  , intShlHelper
  , intShrHelper
  , intZshrHelper
  , intComplementHelper
  , numDivHelper
  , numModHelper
  , numPowHelper
  , failHelper
  , refClass
  , leftClass
  , tcoJumpClass
  , isTcoJumpHelper
  , affHelper
  , affSyncHelper
  , affCallbackHelper
  , runMainHelper
  , exportDecorator
  , adaptRecordHelper
  , adaptEffectCbHelper
  ) where

packageDir :: String
packageDir = "_ps"

runtimeModuleName :: String
runtimeModuleName = "_ps.runtime"

runtimeModuleFile :: String
runtimeModuleFile = "runtime.py"

runtimeImportAlias :: String
runtimeImportAlias = "_rt"

foreignImportAlias :: String
foreignImportAlias = "_ffi"

unitConst :: String
unitConst = "UNIT"

bindingHelper :: String
bindingHelper = "binding"

i32Helper :: String
i32Helper = "i32"

intDivHelper :: String
intDivHelper = "int_div"

intModHelper :: String
intModHelper = "int_mod"

intShlHelper :: String
intShlHelper = "int_shl"

intShrHelper :: String
intShrHelper = "int_shr"

intZshrHelper :: String
intZshrHelper = "int_zshr"

intComplementHelper :: String
intComplementHelper = "int_complement"

numDivHelper :: String
numDivHelper = "num_div"

numModHelper :: String
numModHelper = "num_mod"

numPowHelper :: String
numPowHelper = "num_pow"

failHelper :: String
failHelper = "fail"

refClass :: String
refClass = "Ref"

leftClass :: String
leftClass = "LeftBox"

tcoJumpClass :: String
tcoJumpClass = "TcoJump"

isTcoJumpHelper :: String
isTcoJumpHelper = "is_tco_jump"

affHelper :: String
affHelper = "pypurs_aff"

affSyncHelper :: String
affSyncHelper = "pypurs_aff_sync"

affCallbackHelper :: String
affCallbackHelper = "pypurs_aff_callback"

runMainHelper :: String
runMainHelper = "run_main"

exportDecorator :: String
exportDecorator = "pypurs_export"

adaptRecordHelper :: String
adaptRecordHelper = "adapt_record"

adaptEffectCbHelper :: String
adaptEffectCbHelper = "adapt_effect_cb"
