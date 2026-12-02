package zhtml2pdf

import (
	"errors"
	"testing"
)

type fakeBackend struct {
	output    []byte
	size      int
	frees     int
	deinits   int
	contentOK bool
}

func (f *fakeBackend) Init()                      {}
func (f *fakeBackend) Deinit()                    { f.deinits++ }
func (f *fakeBackend) Convert(_, _, _ string) int { return f.size }
func (f *fakeBackend) Content(int) ([]byte, error) {
	if !f.contentOK {
		return nil, errors.New("missing output")
	}
	return append([]byte(nil), f.output...), nil
}
func (f *fakeBackend) Free()             { f.frees++ }
func (f *fakeBackend) Cancel()           {}
func (f *fakeBackend) SetTimeout(uint32) {}

func TestConvertCopiesAndFrees(t *testing.T) {
	fake := &fakeBackend{output: []byte("UERG"), size: 4, contentOK: true}
	converter, _ := newConverter(fake)
	output, err := converter.Convert("file:///input.html", "", "")
	if err != nil || output != "UERG" {
		t.Fatalf("output = %q, err = %v", output, err)
	}
	if fake.frees != 1 {
		t.Fatalf("free calls = %d", fake.frees)
	}
}

func TestCloseIsIdempotent(t *testing.T) {
	fake := &fakeBackend{}
	converter, _ := newConverter(fake)
	_ = converter.Close()
	_ = converter.Close()
	if fake.deinits != 1 {
		t.Fatalf("deinit calls = %d", fake.deinits)
	}
	if _, err := converter.Convert("file:///input.html", "", ""); err == nil {
		t.Fatal("conversion after close succeeded")
	}
}
