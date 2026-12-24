package main

import (
	"fmt"
	"os"

	"github.com/shibanyu333/maildeck/internal/cli"
)

func main() {
	if err := cli.Run(os.Args[1:]); err != nil {
		fmt.Fprintf(os.Stderr, "错误：%s\n", err)
		os.Exit(1)
	}
}
