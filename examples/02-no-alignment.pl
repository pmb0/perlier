#: No column alignment: a new key does not touch the other lines
my %config = (
    host            => 'localhost',
    port            => 5432,
    max_connections => 20,
    timeout         => $ENV{DB_TIMEOUT} // 30,
);
my $user    = $users->find($id)                    // return;
my $orders  = $user->orders->search({ open => 1 }) // [];
