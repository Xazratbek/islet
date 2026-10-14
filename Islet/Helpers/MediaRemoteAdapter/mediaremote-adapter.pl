#!/usr/bin/perl
use strict;
use warnings;
use DynaLoader;

my $path = shift @ARGV or die "usage: mediaremote-adapter.pl <dylib>\n";
my $handle = DynaLoader::dl_load_file($path, 0) or die "load failed: " . DynaLoader::dl_error() . "\n";
my $symbol = DynaLoader::dl_find_symbol($handle, "mr_adapter_run") or die "symbol missing: " . DynaLoader::dl_error() . "\n";
my $run = DynaLoader::dl_install_xsub("main::mr_adapter_run", $symbol);
&$run();
