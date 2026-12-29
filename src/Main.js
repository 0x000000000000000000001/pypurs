export const cliArgs = () => process.argv.slice(2);

export const exitFailure = () => {
  process.exit(1);
};

export const exitSuccess = () => {};

export const noPurlogEnv = () => {
  const v = (process.env.PYPURS_NO_PURLOG || '').trim().toLowerCase();
  return v === '1' || v === 'true';
};
