#: Nested constructor calls
#: Arguments break from the outside in, one per line, with trailing commas.
my $client = Sentry::Client->new(transport => Sentry::Transport::HTTP->new(dsn => $dsn, timeout => $timeout), options => {%options});
