#! /usr/bin/env python2
import os
from subprocess import check_output

def get_pass(account):
    return check_output([os.path.expanduser("~/.config/dotfiles/bin/vw-get"), "server/" + account]).splitlines()[0].decode()


if __name__ == '__main__':
    print(get_pass('tonks'))
