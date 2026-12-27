package Rsnapshot::Config::Error;
use Agentic::Strict;
use Rsnapshot::State ();
use Rsnapshot::Log ();
use Rsnapshot::Display ();
use Types::Standard qw(InstanceOf Maybe Int Str Optional);
use Agentic::Contract;

our $VERSION = '0.01';

# Reports one bad config line: the file and line number, then the offending
# text wrapped to fit, and marks the whole config as invalid.

fun config_err => (
    args    => [ InstanceOf ['Rsnapshot::State'], Maybe [Int], Maybe [Str] ],
    code    => sub ($state, $line_num, $errstr) {
        $line_num //= -1;
        $errstr   //= 'config_err() called without an error string!';

        # show the user the file and line number
        Rsnapshot::Log::print_err( $state, $state->config_file . " on line $line_num:", 1 );

        # print out the offending line: no further than 69 columns, since every
        # line starts with 'ERROR: ', and indent continuation lines by 9
        Rsnapshot::Log::print_err(
            $state,
            Rsnapshot::Display::wrap_cmd( $errstr, 69, 9 ),
            1
        );

        # invalidate entire config file
        $state->set_config_perfect(0);

        return;
    },
);

1;
