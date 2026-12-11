package Perlier::Verify;
use v5.36;

# Proves (as far as perl itself can tell) that formatting changed nothing
# but layout:
#   1. both versions compile to the same op tree, compared as B::Deparse
#      output with explicit parentheses (-p), so precedence changes show;
#   2. comments, POD and heredoc bodies are the same, in the same order
#      (they are not in the op tree);
#   3. the formatted version parses without new errors.
# Compiling runs BEGIN blocks and `use`, exactly like `perl -c`.

use IPC::Run3 qw(run3);

sub new ($class, %opt) { return bless {%opt}, $class }

# Undef when equivalent, else a short reason.
sub differences ($self, $text, $out, $bytes, $out_bytes) {
  my $p = $self->{perlier};
  my $before = _opaque_parts($p->parse($text)->root_node);
  my $after  = _opaque_parts($p->parse($out)->root_node);
  return 'new parse errors' if $after->{errors} > $before->{errors};
  for my $kind (qw(comment pod heredoc_content)) {
    return "$kind changed" if join("\0", @{ $before->{$kind} }) ne join("\0", @{ $after->{$kind} });
  }

  my ($ok_a, $dep_a) = $self->deparse($bytes);
  return "original does not compile, cannot verify: " . (split /\n/, $dep_a)[0] if !$ok_a;
  my ($ok_b, $dep_b) = $self->deparse($out_bytes);
  return 'formatted code does not compile' if !$ok_b;
  if ($dep_a ne $dep_b) {
    # A layout change moves every line, so __LINE__ values differ. Whether
    # the code relies on where its lines are (__LINE__ + 1) only it knows.
    return 'op tree differs: __LINE__ depends on the layout' if $before->{line_tokens};
    return 'op tree differs';
  }
  return;
}

sub _opaque_parts ($root) {
  my %parts = (errors => 0, line_tokens => 0, comment => [], pod => [], heredoc_content => []);
  my @todo = ($root);
  while (my $n = shift @todo) {
    my $t = $n->type;
    $parts{errors}++ if $t eq 'ERROR' || $n->is_missing;
    $parts{line_tokens}++ if $t eq '__LINE__' && !$n->is_named;
    if (exists $parts{$t} && ref $parts{$t}) {
      push @{ $parts{$t} }, $n->text;
      next;
    }
    unshift @todo, $n->child_nodes;
  }
  return \%parts;
}

# Compiled from stdin, so both versions have the same file name: __FILE__
# and the subs B::Deparse picks by file then agree.
sub deparse ($self, $bytes) {
  # B::Deparse lists stubs in hash order: make it the same for both runs
  local $ENV{PERL_HASH_SEED} = 0;
  local $ENV{PERL_PERTURB_KEYS} = 0;
  my @cmd = ($^X, (map { "-I$_" } @{ $self->{inc} }), '-MO=Deparse,-p', '-');
  run3 \@cmd, \$bytes, \my $dep, \my $err;
  return $? == 0 ? (!!1, $dep) : (!!0, $err);
}

1;
