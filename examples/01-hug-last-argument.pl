#: Last argument hugged
#: A callback as the last argument stays on the call's line; only its body breaks (Prettier's "last argument expansion").
$app->hook(around_dispatch => sub ($next, $c) { my $span = start_span($c); $next->(); $span->finish });
