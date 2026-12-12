#!/usr/bin/env perl
# Formats every file under corpus/ and reports per file: status, verbatim
# regions, timing. Formatted results go to corpus-out/ for review.
use v5.26;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures);
use FindBin;
use lib "$FindBin::RealBin/../lib", "$FindBin::RealBin/../blib/arch";
use File::Find;
use File::Path qw(make_path);
use File::Basename qw(dirname);
use Time::HiRes qw(time);
use Perlier;

my $root = "$FindBin::RealBin/..";
my @inc = @ARGV ? @ARGV : ("$FindBin::RealBin/../corpus");
my $p = Perlier->new(inc => \@inc);
my $unchecked = Perlier->new(verify => 0);
my @files;
find(sub { push @files, $File::Find::name if /\.p[ml]\z/ }, "$root/corpus");

printf "%-48s %5s %-10s %4s %7s %7s  %s\n", qw(
  file lines status verb fmt_ms total_ms reason
);
my %sum;
for my $f (sort @files) {
  my $bytes = do {
    open my $fh, '<:raw', $f or die;
    local $/;
    <$fh>;
  };
  my $t0 = time;
  my $fast = $unchecked->format_source($bytes);
  my $t1 = time;
  my $res = $p->format_source($bytes);
  my $t2 = time;
  (my $rel = $f) =~ s{^\Q$root\E/corpus/}{};
  my $out = "$root/corpus-out/$rel";
  make_path(dirname($out));
  open my $fh, '>:raw', $out or die;
  print {$fh} $fast->output;
  my @v = $res->verbatim;
  my $vlines = 0;
  $vlines += $_->[2] - $_->[1] + 1
    for grep { $_->[0] ne 'pod' && $_->[0] ne '__END__' } @v;
  my $lines = () = $bytes =~ /\n/g;
  printf "%-48s %5d %-10s %4d %7.0f %7.0f  %s\n",
    $rel,
    $lines,
    $res->status,
    $vlines,
    ($t1 - $t0) * 1000,
    ($t2 - $t1) * 1000,
    $res->reason //
      join ', ', map { "$_->[0]\@$_->[1]" } grep { $_->[0] ne 'pod' } @v;
  $sum{$res->status}++;
}
say join ', ', map { "$_: $sum{$_}" } sort keys %sum;
