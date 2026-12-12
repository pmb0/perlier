package Perlier::HashKey;
use v5.26;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures);

use Exporter qw(import);
our @EXPORT_OK = qw(number_key);

# A key '4860' may lose its quotes only where it surely ends up as a hash
# key: there the number becomes the same string. Elsewhere a number and a
# string differ, as JSON tells ([1] is not ["1"]). The formatter asks this
# before unquoting, and verification before taking both for the same.

my %SCALAR = map { $_ => 1 } qw(
  string_literal interpolated_string_literal number autoquoted_bareword scalar
  undef_expression anonymous_hash_expression anonymous_array_expression
  anonymous_subroutine_expression
);

# The digits of a key that is a plain decimal number, quoted or not, when
# it is a key of a hash for sure; else undef
sub number_key($n) {
  my $digits = _digits($n) // return undef;
  my $list = $n->parent // return undef;
  return undef if $list->type ne 'list_expression' || !_hash_list($list);
  my @kids = grep { $_->type ne 'comment' } $list->child_nodes;
  my $index = 0;
  for my $i (0 .. $#kids) {
    my $k = $kids[$i];
    next if !$k->is_named;
    if ($k->start_char == $n->start_char && $k->end_char == $n->end_char) {
      my $next = $kids[$i + 1];
      return $index % 2 == 0 && $next && $next->type eq '=>' ? $digits : undef;
    }
    # Each item before it one scalar, so the key stays at a key's place
    return undef if !$SCALAR{$k->type};
    $index++;
  }
  return undef;
}

# 0123 is octal, 1_000 and 1e3 read as other numbers, and past 15 digits
# a number may not read back as the same string
sub _digits($n) {
  my $text;
  if ($n->type eq 'number') {
    $text = $n->text;
  } elsif ($n->type =~ /\A(?:interpolated_)?string_literal\z/) {
    my @kids = $n->child_nodes;
    return undef if @kids != 3 || $kids[1]->type ne 'string_content';
    $text = $kids[1]->text;
  } else {
    return undef;
  }
  return $text =~ /\A(?:0|[1-9][0-9]{0,14})\z/ ? $text : undef;
}

# { LIST } or %h = (LIST): the items are the hash's keys and values
sub _hash_list($list) {
  my $holder = $list->parent // return !!0;
  return !!1 if $holder->type eq 'anonymous_hash_expression';
  return !!0 if $holder->type ne 'parenthesized_expression';
  my $assign = $holder->parent // return !!0;
  return !!0 if $assign->type ne 'assignment_expression';
  my ($left, $op, $right) = $assign->child_nodes;
  return !!0
    if !$right || $op->type ne '=' || $right->start_char != $holder->start_char;
  my $var =
    $left->type =~ /\A(?:variable_declaration|localization_expression)\z/
      ? (grep { $_->is_named } $left->child_nodes)[-1]
      : $left;
  return $var && $var->type eq 'hash';
}

1;
