#!/usr/bin/env perl
# Odd Perl from elsewhere, such as perltidy's t/snippets/*.in, run through
# the formatter without compiling any of it: foreign code is never executed,
# so B::Deparse is not used. For each file it reports
#   - a crash: the formatter died with something other than a refusal;
#   - the reason the formatter refused it;
#   - a change the fast verification cannot prove (would need B::Deparse);
#   - output that changes again when formatted a second time.
# Exits 1 on a crash or a second-run change.
#   perl xt/torture.pl /tmp/perlier-torture/perltidy/t/snippets
use v5.26;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures);

use FindBin ();
use lib "$FindBin::RealBin/../lib";
use File::Find ();
use Perlier;
use Perlier::Verify;

my @dirs = @ARGV or die "usage: $0 DIR...\n";
my @files;
File::Find::find(
  {
    no_chdir => 1,
    wanted => sub { push @files, $_ if -f && /\.(?:in|pl|pm|t)\z/ },
  },
  @dirs,
);

my $p = Perlier->new(verify => 0, check_stable => 0);
my (%count, %refused, @crashed, @unproven, @unstable);
for my $file (sort @files) {
  open my $fh, '<:raw', $file or next;
  my $bytes = do {
    local $/;
    <$fh>;
  };
  my ($text) = Perlier::_decode($bytes);
  my $out = eval { ($p->format_text($text))[0] };
  if (!defined $out) {
    my $err = $@;
    if (ref $err eq 'HASH') {
      my $why = $err->{unformattable} // join ' ', %$err;
      push @{$refused{$why}}, $file;
      $count{refused}++;
    } else {
      push @crashed, [$file, $err =~ s/\s+\z//r];
      $count{crashed}++;
    }
    next;
  }
  if ($out eq $text) {
    $count{unchanged}++;
    next;
  }
  $count{formatted}++;
  my ($was, $is) = map { $p->parse($_)->root_node } $text, $out;
  push @unproven, $file
    if !Perlier::Verify::_same_tokens($was, $text, $is, $out);
  my $again = eval { ($p->format_text($out))[0] };
  push @unstable, $file if !defined $again || $again ne $out;
}

say "$_: ", $count{$_} // 0 for qw(formatted unchanged refused crashed);
say 'needs B::Deparse (not run): ', scalar @unproven;
say 'changes on a second run: ', scalar @unstable;
if (%refused) {
  say "\nrefused:";
  for my $why (sort { @{$refused{$b}} <=> @{$refused{$a}} } keys %refused) {
    my @f = @{$refused{$why}};
    say '  ',
      scalar @f,
      " x $why: ",
      join ' ', map { s{.*/}{}r } @f[0 .. ($#f < 4 ? $#f : 4)];
  }
}
say "\ncrashed:\n", map { "  $_->[0]: $_->[1]\n" } @crashed if @crashed;
say "\nchanges on a second run:\n", map { "  $_\n" } @unstable if @unstable;
say "\nneeds B::Deparse:\n", map { "  $_\n" } @unproven if @unproven;
exit(@crashed || @unstable ? 1 : 0);
