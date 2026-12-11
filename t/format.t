use v5.36;
use Test2::V0;

use Perlier;

my $perlier = Perlier->new(width => 40, verify => 0);

# [name, input, expected]: each expected output must also be stable.
my @cases = (
  ['flat when it fits', <<~'IN', <<~'OUT'],
    my %h = (a=>1,b  =>  2,);
    IN
    my %h = (a => 1, b => 2);
    OUT

  ['broken: one item per line, trailing comma, no alignment', <<~'IN', <<~'OUT'],
    my %h = (alpha   => 1, beta    => 2, gamma   => 3);
    IN
    my %h = (
      alpha => 1,
      beta => 2,
      gamma => 3,
    );
    OUT

  ['hash refs keep spaces inside braces', <<~'IN', <<~'OUT'],
    my $h = {a => [1,2]};
    IN
    my $h = { a => [1, 2] };
    OUT

  ['last sub argument hugged', <<~'IN', <<~'OUT'],
    $app->hook(before_dispatch => sub ($c) { $c->x; $c->y });
    IN
    $app->hook(before_dispatch => sub ($c) {
      $c->x;
      $c->y;
    });
    OUT

  ['one-statement anonymous sub stays flat', <<~'IN', <<~'OUT'],
    has x => sub { [] };
    IN
    has x => sub { [] };
    OUT

  ['long method chain breaks before ->', <<~'IN', <<~'OUT'],
    my $r = $self->ua->get($url)->result->json;
    IN
    my $r = $self->ua
      ->get($url)
      ->result
      ->json;
    OUT

  ['logical chain in a condition', <<~'IN', <<~'OUT'],
    if ($alpha && $beta && $gamma && $delta) { go() }
    if ($alpha_value && $beta_value && $gamma_value) { go() }
    IN
    if (
      $alpha && $beta && $gamma && $delta
    ) {
      go();
    }
    if (
      $alpha_value &&
      $beta_value &&
      $gamma_value
    ) {
      go();
    }
    OUT

  ['ternary breaks as a whole', <<~'IN', <<~'OUT'],
    my $x = $condition ? $then_value : $else_value;
    IN
    my $x =
      $condition
        ? $then_value
        : $else_value;
    OUT

  ['postfix modifier moves to the next line', <<~'IN', <<~'OUT'],
    return $self->value_of($key) if $self->has($key);
    IN
    return $self->value_of($key)
      if $self->has($key);
    OUT

  ['cuddled else, blocks always broken', <<~'IN', <<~'OUT'],
    if ($x) { a() }
    elsif ($y) { b() } else { c() }
    IN
    if ($x) {
      a();
    } elsif ($y) {
      b();
    } else {
      c();
    }
    OUT

  ['comments stay attached, blank lines collapse to one', <<~'IN', <<~'OUT'],
    my $x = 1;    # why



    # about y
    my $y = 2;
    IN
    my $x = 1; # why

    # about y
    my $y = 2;
    OUT

  ['comments inside a list', <<~'IN', <<~'OUT'],
    my @l = (
      1, # one

      # two follows
      2,
    );
    IN
    my @l = (
      1, # one

      # two follows
      2,
    );
    OUT

  ['heredoc statement kept verbatim', <<~'IN', <<~'OUT'],
    my $t = foo(<<~EOT,   1);
        keep   this
        EOT
    my %h = (a=>1);
    IN
    my $t = foo(<<~EOT,   1);
        keep   this
        EOT
    my %h = (a => 1);
    OUT

  ['perlier-ignore keeps the next statement', <<~'IN', <<~'OUT'],
    # perlier-ignore
    my @m = (1,0,
             0,1);
    my @n = (1,0);
    IN
    # perlier-ignore
    my @m = (1,0,
             0,1);
    my @n = (1, 0);
    OUT

  ['-bareword keys survive', <<~'IN', <<~'OUT'],
    use Mojo::Base 'Base', -signatures;
    IN
    use Mojo::Base 'Base', -signatures;
    OUT

  ['no trailing comma that map would swallow', <<~'IN', <<~'OUT'],
    return { map { ($_ => normalize($h{$_})) } keys %h };
    IN
    return {
      map {
        ($_ => normalize($h{$_}))
      } keys %h
    };
    OUT

  ['POD stays at column 0, untouched', <<~'IN', <<~'OUT'],
    sub f {1}

    =head1  NAME

      indented   verbatim

    =cut

    1;
    IN
    sub f {
      1;
    }

    =head1  NAME

      indented   verbatim

    =cut

    1;
    OUT
);

for my $case (@cases) {
  my ($name, $in, $want) = @$case;
  my ($got) = $perlier->format_text($in);
  is $got, $want, $name;
  my ($again) = $perlier->format_text($got);
  is $again, $got, "$name: idempotent";
}

subtest 'a statement the grammar cannot parse is left as written' => sub {
  my $in = "my \$p = _JITTER * (2 * rand() - 1);\nmy \@x = (1,2);\n";
  my ($got, $verbatim) = $perlier->format_text($in);
  is $got, "my \$p = _JITTER * (2 * rand() - 1);\nmy \@x = (1, 2);\n";
  is $verbatim, [['parse error', 1, 1]];
};

done_testing;
