#: Last argument hugged
$app->hook(around_dispatch => sub ($next, $c) { my $span = start_span($c); $next->(); $span->finish });
