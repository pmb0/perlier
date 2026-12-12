#: Nested constructor calls
my $client = My::Client->new(transport => My::Transport::HTTP->new(dsn => $dsn, timeout => $timeout), options => {%options});
