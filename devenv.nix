{ multiverse, ... }:

{
    # https://devenv.sh/packages/#pinning-several-packages
  packages = multiverse.pins {
    erlang = "28.5.0.8";
    gleam = "1.19.2";
    just = "1.58.0";
    dprint = "0.55.2";
    rebar3 = "3.27.0";
    git = "2.55.0";
  };

  env = {
    ENVIRONMENT = "local";
  };

  # enterShell = ''
  #   export GOLEMIO_API_KEY="$(
  #     pass-cli item view \
  #       --share-id NxClJmVnMH-kEBfXUx0JvJu9uOTAJ1Sh_x-qJi8TUQ2kB1sBr34d7nUUbBWfbc7zMQSeivzmSPgmQIWJA4B9hw== \
  #       --item-id msdEdGRY7H9NxKOOTHZnr0gRaKRAXC1XyJ7UESudmk8mItGDrJ6lqcc130qfkpvPVjDzI7b6jRPhcAeKlyi22w== \
  #       --field 'API Key'
  #   )"
  # '';
}
