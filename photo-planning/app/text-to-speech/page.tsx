import type { Metadata } from "next";
import TextToSpeech from "./TextToSpeech";

export const metadata: Metadata = {
  title: "Text to Speech — BrooksL",
  description: "Paste any text and have it read aloud with your choice of voice and speed. Runs in your browser.",
  robots: { index: true, follow: true },
};

export default function Page() {
  return <TextToSpeech />;
}
