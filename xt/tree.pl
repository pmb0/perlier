#!/usr/bin/env perl
# Debug aid: prints the syntax tree of a snippet (argument) or of stdin.
use v5.26;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures);
use FindBin;
use lib "$FindBin::RealBin/../lib", "$FindBin::RealBin/../blib/arch";
use Perlier;

my $src =
  @ARGV
    ? join(' ', @ARGV)
    : do {
      local $/;
      <STDIN>;
    };
dump_node(Perlier->new->parse($src)->root_node, 0);

sub dump_node ($n, $depth) {
  my $leaf = !$n->child_count ? ' ' . ($n->text =~ s/\n/\\n/gr) : '';
  say '  ' x $depth, $n->is_named ? $n->type : "'" . $n->type . "'", $leaf;
  dump_node($_, $depth + 1) for $n->child_nodes;
}
