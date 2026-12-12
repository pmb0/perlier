use v5.26;
use warnings;
use feature qw(signatures);
use Test2::V0;
no warnings qw(experimental::signatures); # Test2::V0 turns all warnings on

use File::Path qw(make_path);
use File::Temp qw(tempdir);
use IPC::Run3 qw(run3);

my $dir = tempdir(CLEANUP => 1);
for my $f (qw(lib/A.pm lib/B/C.pm t/a.t bin/run.pl app.psgi README.md .git/hook.pl blib/lib/A.pm local/lib/X.pm)) {
  make_path($dir . '/' . ($f =~ s{/?[^/]+\z}{}r));
  open my $fh, '>', "$dir/$f" or die;
  print {$fh} "my \$x=1;\n";
}

run3 [$^X, 'script/perlier', '--check', $dir], undef, \my $out, \my $err;
is(
  [split /\n/, $out],
  [map { "$dir/$_" } qw(app.psgi bin/run.pl lib/A.pm lib/B/C.pm t/a.t)],
  'a directory stands for its Perl files, without hidden directories and build output',
);
is($? >> 8, 1, 'unformatted files exit 1');

done_testing;
