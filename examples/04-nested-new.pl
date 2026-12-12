#: Nested constructor calls
#: Arguments break from the outside in, one per line, with trailing commas.
my $client = My::Client->new(transport => My::Transport::HTTP->new(dsn => $dsn, timeout => $timeout), options => {%options});
