#: No alignment
my %defaults = (
    dsn             => undef,
    sample_rate     => 1,
    max_breadcrumbs => 100,
    environment     => $ENV{APP_ENVIRONMENT} // 'production',
);
my $id     = $tx->connection                      // return;
my $stream = Mojo::IOLoop->singleton->stream($id) // return;
