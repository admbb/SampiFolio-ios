use sf_protocol::mathnote_v2::{import_for_workspace,export_mathnote_v2};
fn main(){let s=std::fs::read_to_string(std::env::args().nth(1).unwrap()).unwrap();
match import_for_workspace(&s){Ok(doc)=>println!("{}",export_mathnote_v2(&doc)),Err(e)=>println!("ERROR {}",e)}}
